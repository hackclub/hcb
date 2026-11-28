# frozen_string_literal: true

require "rails_helper"

RSpec.describe PaymentMailer, type: :mailer do
  describe "#sent" do
    def render_sent_text(payment)
      mail = described_class.with(payment:).sent
      mail.deliver_now
      Nokogiri::HTML5.parse(mail.html_part.body.to_s).text.squish
    end

    it "explains local bank transfer delivery and no Wise account needed" do
      legal_entity = create(:legal_entity)
      payee = create(:payee, legal_entity:)
      details = create(:wise_transfer_payout_method_details, currency: "GBP", bank_name: "Barclays")
      payout_method = create(:legal_entity_payout_method, legal_entity:, details:, default: true)
      payment = create(:payment, :sent, payee:)
      create(:payment_attempt, payment:, payout_method:, aasm_state: :sent)

      text = render_sent_text(payment)
      expect(text).to include("directly to your bank account at Barclays as a local bank transfer via Wise")
      expect(text).to include("You don't need a Wise account")
    end

    it "falls back to default_payout_method when current_attempt is nil and handles blank bank_name" do
      legal_entity = create(:legal_entity)
      payee = create(:payee, legal_entity:)
      details = create(:wise_transfer_payout_method_details, currency: "EUR", bank_name: nil)
      create(:legal_entity_payout_method, legal_entity:, details:, default: true)
      payment = create(:payment, :sent, payee:)

      text = render_sent_text(payment)
      expect(text).to include("directly to your bank account as a local bank transfer via Wise")
      expect(text).not_to include("account at")
    end

    it "describes ACH, check, and wire payout delivery" do
      allow(ColumnService).to receive(:get).and_return({ "country_code" => "GB" })

      {
        legal_entity_payout_method_ach: "via ACH transfer to your bank account and usually arrives in 2-3 business days",
        legal_entity_payout_method_check: "A check is being mailed to your address and usually arrives in 10-12 business days",
        legal_entity_payout_method_wire: "via international wire transfer to your bank account and usually arrives in 2-3 business days",
      }.each do |factory_name, expected_phrase|
        legal_entity = create(:legal_entity)
        payee = create(:payee, legal_entity:)
        payout_method = create(factory_name, legal_entity:, default: true)
        payment = create(:payment, :sent, payee:)
        create(:payment_attempt, payment:, payout_method:, aasm_state: :sent)

        expect(render_sent_text(payment)).to include(expected_phrase)
      end
    end
  end
end
