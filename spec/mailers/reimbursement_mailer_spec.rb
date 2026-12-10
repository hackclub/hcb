# frozen_string_literal: true

require "rails_helper"

RSpec.describe ReimbursementMailer do
  describe "#review_requested" do
    it "doesn't notify managers who opted out of reviewing" do
      event = create(:event)
      reviewer = create(:user, email: "reviewer@example.com")
      opted_out = create(:user, email: "opted-out@example.com")
      create(:organizer_position, user: reviewer, event:, role: :manager)
      opted_out_position = create(:organizer_position, user: opted_out, event:, role: :manager)
      report = create(:reimbursement_report, event:)

      expect(described_class.with(report:).review_requested.to).to include("opted-out@example.com", "reviewer@example.com")

      opted_out_position.reimbursement_reviewer_opt_ins.destroy_all

      expect(described_class.with(report:).review_requested.to).to eq(["reviewer@example.com"])
    end
  end

  describe "#expenses_approved" do
    it "renders the list of expenses in their original currency" do
      user = create(
        :user,
        full_name: "Test User",
        email: "user@example.com",
      )
      user.personal_legal_entity.payout_methods.create!(
        default: true,
        details: LegalEntity::PayoutMethod::WiseTransfer.new(
          address_line1: "123 Rue Main",
          address_city: "Shawinigan",
          address_state: "QC",
          recipient_country: "CA",
          address_postal_code: "G0X1L0",
          currency: "CAD",
        )
      )
      event = create(:event, name: "Daydream")

      report = Reimbursement::Report.create!(
        name: "Food & drinks for event",
        user:,
        event:,
        currency: "CAD",
      )

      drinks = report.expenses.create!(value: 12.34, memo: "Drinks", transaction_category_slug: "food-fun")
      ReceiptService::Create.new(
        receiptable: drinks,
        uploader: user,
        attachments: [file_fixture("receipt.png")],
        upload_method: :receipts_page
      ).run!

      food = report.expenses.create!(value: 34.56, memo: "Food", transaction_category_slug: "food-fun")
      ReceiptService::Create.new(
        receiptable: food,
        uploader: user,
        attachments: [file_fixture("receipt.png")],
        upload_method: :receipts_page
      ).run!

      report.mark_submitted!

      mail = described_class.with(report:, expenses: report.expenses).expenses_approved

      expect { mail.deliver_now }.to send_email(
        from: "hcb@staging.hcb.hackclub.com",
        to: "user@example.com",
        subject: "[Reimbursements] Expenses approved for Food & drinks for event"
      )

      body = Nokogiri::HTML5.parse(mail.html_part.body.to_s)

      expect(body.css("ul li").map { |el| el.text.squish }).to eq(
        ["Drinks for $12.34 CAD", "Food for $34.56 CAD"]
      )
    end
  end

  describe "#reimbursement_approved" do
    it "tells a local bank transfer reimbursee no Wise account is needed and names their bank" do
      user = create(:user, email: "uk@example.com")
      details = create(:wise_transfer_payout_method_details, currency: "GBP", bank_name: "Barclays")
      payout_method = create(:legal_entity_payout_method, legal_entity: user.personal_legal_entity, details:)
      report = create(:reimbursement_report, user:, name: "Stickers", currency: "GBP", legal_entity_payout_method: payout_method)

      mail = described_class.with(report:).reimbursement_approved
      mail.deliver_now
      text = Nokogiri::HTML5.parse(mail.html_part.body.to_s).text.squish

      expect(text).to include("local bank transfer")
      expect(text).to include("to your account at Barclays")
      expect(text).to include("you don't need a Wise account")
    end

    it "handles a missing bank_name cleanly for a local bank transfer" do
      user = create(:user, email: "eu@example.com")
      details = create(:wise_transfer_payout_method_details, currency: "EUR", bank_name: nil)
      payout_method = create(:legal_entity_payout_method, legal_entity: user.personal_legal_entity, details:)
      report = create(:reimbursement_report, user:, name: "Venue deposit", currency: "EUR", legal_entity_payout_method: payout_method)

      mail = described_class.with(report:).reimbursement_approved
      mail.deliver_now
      text = Nokogiri::HTML5.parse(mail.html_part.body.to_s).text.squish

      expect(text).to include("local bank transfer")
      expect(text).not_to include("to your account at")
      expect(text).to include("you don't need a Wise account")
    end
  end

  describe "#wise_transfer_failed" do
    it "tells the reimbursee why their local bank transfer failed and where to fix their details" do
      create(:event, id: EventMappingEngine::EventIds::REIMBURSEMENT_CLEARING)
      user = create(:user, email: "user@example.com")
      report = create(:reimbursement_report, user:, name: "Food & drinks for event")
      payout_holding = Reimbursement::PayoutHolding.create!(report:, amount_cents: 130_00, aasm_state: :failed)

      mail = described_class.with(reimbursement_payout_holding: payout_holding, reason: "Account number is invalid").wise_transfer_failed

      expect { mail.deliver_now }.to send_email(
        to: "user@example.com",
        subject: "[Reimbursements] Action required: couldn't send payout for Food & drinks for event"
      )

      body = Nokogiri::HTML5.parse(mail.html_part.body.to_s)
      expect(body.css("pre").map(&:text)).to eq(["Account number is invalid"])
      expect(body.text).to include("You don't need a Wise account")
      expect(body.css("a").map { |a| a["href"] }).to include(Rails.application.routes.url_helpers.settings_payouts_url)
    end

    it "omits the error block when no reason is provided" do
      create(:event, id: EventMappingEngine::EventIds::REIMBURSEMENT_CLEARING)
      user = create(:user, email: "user@example.com")
      report = create(:reimbursement_report, user:, name: "Food & drinks for event")
      payout_holding = Reimbursement::PayoutHolding.create!(report:, amount_cents: 130_00, aasm_state: :failed)

      mail = described_class.with(reimbursement_payout_holding: payout_holding, reason: nil).wise_transfer_failed
      mail.deliver_now

      body = Nokogiri::HTML5.parse(mail.html_part.body.to_s)
      expect(body.css("pre")).to be_empty
      expect(body.text).not_to include("Here's the error")
    end
  end

  describe "#failed_payout_reminder" do
    it "reminds the reimbursee their payout failed and where to fix their details" do
      create(:event, id: EventMappingEngine::EventIds::REIMBURSEMENT_CLEARING)
      user = create(:user, email: "user@example.com")
      report = create(:reimbursement_report, user:, name: "Food & drinks for event")
      payout_holding = Reimbursement::PayoutHolding.create!(report:, amount_cents: 130_00, aasm_state: :failed)

      mail = described_class.with(reimbursement_payout_holding: payout_holding, days: 7).failed_payout_reminder

      expect { mail.deliver_now }.to send_email(
        to: "user@example.com",
        subject: "[Reimbursements] Reminder: your payout for Food & drinks for event still needs attention"
      )

      body = Nokogiri::HTML5.parse(mail.html_part.body.to_s)
      expect(body.text.squish).to include("failed to send 7 days ago")
      expect(body.css("a").map { |a| a["href"] }).to include(Rails.application.routes.url_helpers.settings_payouts_url)
    end
  end
end
