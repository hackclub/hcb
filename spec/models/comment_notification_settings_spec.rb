# frozen_string_literal: true

require "rails_helper"

# Who hears about a comment, going by the "comment.my_threads" and
# "comment.all_threads" notification settings (Commentable#comment_recipients).
RSpec.describe "Comment notification settings" do
  let(:event) { create(:event) }
  let(:teammate) { on_team(create(:user)) }
  let(:commenter) { create(:user) }

  def on_team(user, of: event, role: :member)
    create(:organizer_position, user:, event: of, role:)
    user
  end

  def choose(user, frequencies, event: nil)
    Notification::Setting.choose!(user:, event:, frequencies:)
  end

  def recipients(commentable, comment)
    commentable.reload.comment_recipients_for(comment)
  end

  def emails(*users) = users.map(&:email_address_with_name)

  describe "on a transaction" do
    let(:author) { on_team(create(:user)) }
    let(:item) { create(:ledger_item) }

    before do
      # Normally worked out from what the item is linked to, each time it's refreshed
      allow_any_instance_of(Ledger::Item).to receive(:calculate_author).and_return(author)
      create(:ledger_mapping, :on_primary, ledger: event.ledger, ledger_item: item)
      item.refresh!
    end

    it "reaches the team and everyone in the thread by default" do
      outsider = create(:user)
      mentioned = create(:user)
      teammate
      create(:comment, commentable: item, user: outsider)
      comment = create(:comment, commentable: item, user: commenter, content: "cc @#{mentioned.email}")

      expect(recipients(item, comment)).to match_array(emails(author, teammate, outsider, mentioned))
    end

    it "skips teammates who turned off threads they aren't part of, but not the people in the thread" do
      [teammate, author].each { |user| choose(user, { "comment.all_threads" => "off" }) }
      comment = create(:comment, commentable: item, user: commenter)

      expect(recipients(item, comment)).to match_array(emails(author))
    end

    it "still reaches teammates in the thread who turned off their own threads but kept all threads on" do
      earlier_commenter = on_team(create(:user))
      create(:comment, commentable: item, user: earlier_commenter)
      [author, earlier_commenter].each { |user| choose(user, { "comment.my_threads" => "off" }) }
      teammate
      comment = create(:comment, commentable: item, user: commenter)

      expect(recipients(item, comment)).to match_array(emails(author, earlier_commenter, teammate))
    end

    it "skips people in the thread who turned off both, or who turned off their own threads and aren't on the team" do
      outsider = create(:user)
      create(:comment, commentable: item, user: outsider)
      choose(author, { "comment.my_threads" => "off", "comment.all_threads" => "off" })
      choose(outsider, { "comment.my_threads" => "off" })
      teammate
      comment = create(:comment, commentable: item, user: commenter)

      expect(recipients(item, comment)).to match_array(emails(teammate))
    end

    it "applies what they chose for this organization over their defaults" do
      quiet_here = on_team(create(:user))
      loud_here = on_team(create(:user))
      other_event = create(:event)
      on_team(teammate, of: other_event)
      choose(quiet_here, { "comment.all_threads" => "off" }, event:)
      choose(loud_here, { "comment.all_threads" => "off" })
      choose(loud_here, { "comment.all_threads" => "instant" }, event:)
      choose(teammate, { "comment.all_threads" => "off" }, event: other_event)
      comment = create(:comment, commentable: item, user: commenter)

      expect(recipients(item, comment)).to match_array(emails(author, loud_here, teammate))
    end

    it "uses someone's defaults when they're in the thread but not on the team" do
      muted = create(:user)
      listening = create(:user)
      [muted, listening].each { |user| create(:comment, commentable: item, user:) }
      choose(muted, { "comment.my_threads" => "off" })
      choose(listening, { "comment.all_threads" => "off" })
      comment = create(:comment, commentable: item, user: commenter)

      expect(recipients(item, comment)).to match_array(emails(author, listening))
    end

    it "never emails whoever left the comment" do
      comment = create(:comment, commentable: item, user: author)

      expect(recipients(item, comment)).to be_empty
    end

    it "keeps admin-only comments between auditors, who can still turn them off" do
      admin = create(:user, :make_admin)
      muted_admin = create(:user, :make_admin)
      [admin, muted_admin].each { |user| create(:comment, commentable: item, user:) }
      choose(muted_admin, { "comment.my_threads" => "off" })
      teammate
      comment = create(:comment, commentable: item, user: create(:user, :make_admin), admin_only: true)

      expect(recipients(item, comment)).to match_array(emails(admin))
    end

    it "honors the comment setting from before notification settings existed" do
      mine_only = on_team(create(:user, comment_notifications: :my_threads))
      none = on_team(create(:user, comment_notifications: :no_threads))
      create(:comment, commentable: item, user: none)
      comment = create(:comment, commentable: item, user: commenter)

      expect(recipients(item, comment)).to match_array(emails(author))

      create(:comment, commentable: item, user: mine_only)
      expect(recipients(item, create(:comment, commentable: item, user: commenter))).to match_array(emails(author, mine_only))
    end

    it "notifies nobody about an item no organization owns, beyond the thread" do
      allow_any_instance_of(Ledger::Item).to receive(:calculate_author).and_return(nil)
      unmapped = create(:ledger_item)
      earlier_commenter = create(:user)
      create(:comment, commentable: unmapped, user: earlier_commenter)
      comment = create(:comment, commentable: unmapped, user: commenter)

      expect(recipients(unmapped, comment)).to match_array(emails(earlier_commenter))
    end
  end

  describe "on a transaction that only has an HCB code" do
    let(:other_event) { create(:event) }
    let(:hcb_code) { create(:hcb_code) }

    # The two sides of a transfer between organizations
    before do
      allow_any_instance_of(HcbCode).to receive(:events).and_return([event, other_event])
      allow_any_instance_of(HcbCode).to receive(:author).and_return(nil)
    end

    it "reaches both teams by default" do
      on_other_team = on_team(create(:user), of: other_event)
      teammate
      comment = create(:comment, commentable: hcb_code, user: commenter)

      expect(recipients(hcb_code, comment)).to match_array(emails(teammate, on_other_team))
    end

    it "goes by what each person chose for the organization they're on the team of" do
      muted_here = on_team(create(:user))
      muted_elsewhere = on_team(create(:user))
      on_team(muted_elsewhere, of: create(:event))
      on_both = on_team(on_team(create(:user)), of: other_event)
      choose(muted_here, { "comment.all_threads" => "off" }, event:)
      choose(muted_elsewhere, { "comment.all_threads" => "off" }, event: muted_elsewhere.events.excluding(event).first)
      # Muted on one side of the transfer only: the other side still wants it
      choose(on_both, { "comment.all_threads" => "off" }, event:)
      comment = create(:comment, commentable: hcb_code, user: commenter)

      expect(recipients(hcb_code, comment)).to match_array(emails(muted_elsewhere, on_both))

      choose(on_both, { "comment.all_threads" => "off" }, event: other_event)
      expect(recipients(hcb_code, comment)).to match_array(emails(muted_elsewhere))
    end
  end

  describe "on a reimbursement report" do
    let(:submitter) { create(:user) }
    let(:report) { create(:reimbursement_report, user: submitter, event:) }

    it "reaches the submitter and the thread, not the rest of the team" do
      teammate
      reviewer = on_team(create(:user))
      create(:comment, commentable: report, user: reviewer)
      comment = create(:comment, commentable: report, user: commenter)

      expect(recipients(report, comment)).to match_array(emails(submitter, reviewer))
    end

    it "skips people who turned off their own threads, for everything or for this organization" do
      reviewer = on_team(create(:user))
      create(:comment, commentable: report, user: reviewer)
      choose(reviewer, { "comment.my_threads" => "off" }, event:)
      choose(submitter, { "comment.my_threads" => "off" })

      expect(recipients(report, create(:comment, commentable: report, user: commenter))).to be_empty
    end

    it "isn't affected by the setting for other people's threads" do
      choose(submitter, { "comment.all_threads" => "off" })

      expect(recipients(report, create(:comment, commentable: report, user: commenter))).to match_array(emails(submitter))
    end
  end

  describe "on a contractor's invoice" do
    it "reaches the organizers handling it unless they turned off their own threads" do
      manager = on_team(create(:user), role: :manager)
      reviewer = on_team(create(:user), role: :manager)
      legal_entity = create(:legal_entity)
      create(:legal_entity_user, legal_entity:, user: create(:user))
      position = create(:payroll_position, payee: create(:payee, event:, legal_entity:), manager:, aasm_state: :onboarded)
      invoice = position.invoices.create!(name: "Hours", amount_cents: 50_00, start_date: position.start_date, end_date: position.start_date)
      invoice.mark_rejected!(reviewer)
      comment = create(:comment, commentable: invoice, user: commenter)

      expect(recipients(invoice, comment)).to match_array(emails(manager, reviewer))

      choose(reviewer, { "comment.my_threads" => "off" }, event:)
      choose(manager, { "comment.all_threads" => "off" })
      expect(recipients(invoice, comment)).to match_array(emails(manager))
    end
  end

  describe CommentMailer do
    include Rails.application.routes.url_helpers

    it "links to the organization's notification settings" do
      allow(User).to receive(:system_user).and_return(create(:user, email: User::SYSTEM_USER_EMAIL))
      report = create(:reimbursement_report, event:)
      comment = create(:comment, commentable: report, user: commenter)

      mail = described_class.with(comment:).notification

      expect(mail.bcc).to eq([report.user.email])
      expect(mail.body.encoded).to include(settings_notifications_url(event_id: event.slug))
    end
  end
end
