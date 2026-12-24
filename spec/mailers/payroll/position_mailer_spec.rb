# frozen_string_literal: true

require "rails_helper"

RSpec.describe Payroll::PositionMailer, type: :mailer do
  describe "#onboarding" do
    let_it_be(:manager) { create(:user, email: "manager@example.invalid") }
    let_it_be(:event) { create(:event, organizers: [manager]) }
    let_it_be(:payee) { create(:payee, event:) }
    let_it_be(:position) { create(:payroll_position, payee:) }
    let_it_be(:creator) { create(:user, email: "creator@example.invalid") }

    before do
      allow(User).to receive(:system_user).and_return(create(:user, email: User::SYSTEM_USER_EMAIL))

      stub_request(:post, "https://api.docuseal.co/submissions")
        .to_return(status: 201, body: [{ submission_id: "STUBBED" }].to_json, headers: { content_type: "application/json" })
      stub_request(:get, "https://api.docuseal.co/submissions/STUBBED")
        .to_return(
          status: 200,
          body: { submitters: [{ role: "HCB", slug: "hcb-slug" }, { role: "Organizer", slug: "organizer-slug" }, { role: "Contractor", slug: "contractor-slug" }] }.to_json,
          headers: { content_type: "application/json" }
        )

      position.send_contract(organizer_user: creator)
    end

    it "sets reply_to to the event's managers and the position's creator" do
      mail = described_class.with(position:).onboarding

      expect(mail.reply_to).to include("manager@example.invalid", "creator@example.invalid")
    end

    describe "#onboarding_reminder" do
      it "is addressed to the contractor and points to the onboarding page" do
        mail = described_class.with(position:).onboarding_reminder

        expect(mail.to).to include(payee.email)
        expect(mail.subject).to include(event.name)
        expect(mail.reply_to).to include("manager@example.invalid", "creator@example.invalid")
        expect(mail.body.encoded).to include("payroll_positions/#{position.hashid}?email=#{CGI.escape(payee.email)}")
        expect(mail.body.encoded).to include("Make sure to sign in to HCB with <strong>#{payee.email}</strong>")
      end

      it "goes to the legal entity's users when the contractor has an account" do
        legal_entity_user = create(:user, email: "contractor@example.invalid")
        payee.legal_entity.users << legal_entity_user

        mail = described_class.with(position:).onboarding_reminder

        expect(mail.to).to include("contractor@example.invalid")
      end
    end
  end

  describe "#expiring_soon" do
    let_it_be(:manager) { create(:user, email: "manager@example.invalid") }
    let_it_be(:other_manager) { create(:user, email: "other-manager@example.invalid") }
    let_it_be(:event) { create(:event, organizers: [manager, other_manager]) }
    let_it_be(:payee) { create(:payee, event:) }

    before do
      event.organizer_positions.update_all(role: :manager)
    end

    it "goes to the position's manager when one is assigned" do
      position = create(:payroll_position, payee:, manager:, end_date: 7.days.from_now.to_date)

      mail = described_class.with(position:).expiring_soon

      expect(mail.to).to eq(["manager@example.invalid"])
      expect(mail.subject).to include(payee.display_name, event.name, position.end_date.to_fs(:long))
      expect(mail.body.encoded).to include("payroll_positions/#{position.hashid}")
    end

    it "falls back to the event's managers when no manager is assigned" do
      position = create(:payroll_position, payee:, end_date: 7.days.from_now.to_date)

      mail = described_class.with(position:).expiring_soon

      expect(mail.to).to include("manager@example.invalid", "other-manager@example.invalid")
    end
  end

  describe "#ended" do
    let(:event) { create(:event) }
    let(:payee) { create(:payee, event:) }

    it "tells the contractor about the final invoice grace period" do
      position = create(:payroll_position, payee:)
      position.update_columns(start_date: 60.days.ago.to_date, end_date: 1.day.ago.to_date)

      mail = described_class.with(position:).ended

      expect(mail.to).to include(payee.email)
      expect(mail.subject).to include(event.name)
      expect(mail.body.encoded).to include("submit a final invoice", position.final_invoice_deadline.to_date.to_fs(:long))
    end
  end
end
