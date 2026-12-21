# frozen_string_literal: true

require "rails_helper"

RSpec.describe CommentMailer do
  describe "#notification" do
    it "sends a comment on a contractor's invoice to the organizers handling it, never the contractor" do
      allow(User).to receive(:system_user).and_return(create(:user, email: User::SYSTEM_USER_EMAIL))
      event = create(:event, name: "Daydream")
      manager = create(:user, full_name: "Manager Person", email: "manager@example.com")
      create(:organizer_position, event:, user: manager, role: :manager)
      legal_entity = create(:legal_entity)
      contractor = create(:user, full_name: "Contractor Person", email: "contractor@example.com")
      create(:legal_entity_user, legal_entity:, user: contractor)
      payee = create(:payee, event:, legal_entity:)
      reviewer = create(:user, full_name: "Reviewer Person", email: "reviewer@example.com")
      create(:organizer_position, event:, user: reviewer, role: :manager)
      position = create(:payroll_position, payee:, manager:, aasm_state: :onboarded)
      invoice = position.invoices.create!(name: "Hours", amount_cents: 50_00, start_date: position.start_date, end_date: position.start_date)
      invoice.mark_rejected!(reviewer)
      comment = Comment.create!(commentable: invoice, user: manager, content: "Rejected: the dates are outside the contract.")

      mail = described_class.with(comment:).notification

      expect(mail.bcc).to eq(["reviewer@example.com"])
      expect(mail.subject).to eq("New comment on Hours.")
      expect(mail.body.encoded).to include("Rejected: the dates are outside the contract.")
      expect(mail.body.encoded).to include(payroll_invoice_url(invoice, anchor: "comment-#{comment.hashid}"))

      reply = Comment.create!(commentable: invoice, user: reviewer, content: "Agreed.")
      expect(described_class.with(comment: reply).notification.bcc).to eq(["manager@example.com"])
    end

    it "does not send (or raise) when the comment was deleted before the mail is sent" do
      event = create(:event, name: "Daydream")
      owner = create(:user, full_name: "Report Owner", email: "owner@example.com")
      commenter = create(:user, full_name: "Commenter Person", email: "commenter@example.com")

      report = Reimbursement::Report.create!(name: "Travel", user: owner, event:, currency: "USD")
      comment = Comment.create!(commentable: report, user: commenter, content: "hi")

      # Simulate the comment (and therefore every comment on the report) being
      # deleted in the window between the comment being created and the
      # already-enqueued notification mailer job actually running.
      comment.destroy!

      mail = described_class.with(comment:).notification

      expect { mail.deliver_now }.not_to(change { ActionMailer::Base.deliveries.count })
    end

    it "notifies the organizers of a ledger item's event about a comment on the item" do
      allow(User).to receive(:system_user).and_return(create(:user, email: User::SYSTEM_USER_EMAIL))
      event = create(:event, name: "Daydream")
      organizer = create(:user, email: "organizer@example.com")
      create(:organizer_position, event:, user: organizer)
      item = create(:ledger_item, custom_memo: "Pizza for the hackathon")
      create(:ledger_mapping, :on_primary, ledger: event.ledger, ledger_item: item)
      comment = Comment.create!(commentable: item, user: create(:user, full_name: "Commenter Person"), content: "hi")

      mail = described_class.with(comment:).notification
      expect { mail.deliver_now }.to change { ActionMailer::Base.deliveries.count }.by(1)

      expect(mail.bcc).to include("organizer@example.com")
      expect(mail.subject).to eq("New comment on Pizza for the hackathon.")
      expect(mail.html_part.body.to_s).to include("Pizza for the hackathon", "Daydream", "#comment-#{comment.hashid}")
    end
  end
end
