# frozen_string_literal: true

require "rails_helper"

RSpec.describe PaymentMailer, type: :mailer do
  describe "#acceptance_reminder" do
    let_it_be(:payee) { create(:payee) }
    let_it_be(:payment) { create(:payment, payee:) }
    let_it_be(:payout_method) do
      payee.legal_entity.payout_methods.create!(default: true, details: create(:wise_transfer_payout_method_details))
    end

    def reminder_body
      described_class.with(payment:).acceptance_reminder.body.encoded
    end

    it "asks for the payout method when it's missing a date of birth" do
      payout_method.details.update!(recipient_birthday: nil)

      expect(reminder_body).to include("Configure your payout method")
    end

    it "doesn't ask for a payout method that's ready" do
      expect(reminder_body).not_to include("Configure your payout method")
    end

    it "asks for tax information when the payment requires a tax form" do
      expect(reminder_body).to include("Submit your tax information")
    end

    context "when the payment doesn't require a tax form" do
      it "asks only for the payout method when the recipient has a legal entity" do
        payment = create(:payment, payee: create(:payee), classification: :goods)
        body = described_class.with(payment:).acceptance_reminder.body.encoded

        expect(body).to include("Configure your payout method")
        expect(body).not_to include("tax information")
        expect(body).not_to include("Choose who")
      end

      it "asks who's being paid when the recipient has no legal entity" do
        payment = create(:payment, payee: create(:payee, legal_entity: nil), classification: :goods)
        body = described_class.with(payment:).acceptance_reminder.body.encoded

        expect(body).to include("Choose who")
        expect(body).not_to include("tax information")
      end
    end
  end

  describe "#missing_legal_entity" do
    it "links a recipient without a legal entity to choose one, without mentioning tax" do
      payee = create(:payee, legal_entity: nil)
      payment = create(:payment, payee:, classification: :goods)
      mail = described_class.with(payment:).missing_legal_entity

      expect(mail.to).to eq [payee.email]
      expect(mail.subject).to include("You're being paid")
      expect(mail.body.encoded).to include("/payees/#{payee.hashid}/choose_legal_entity")
      expect(mail.body.encoded).not_to match(/\btax\b/i)
    end
  end
end
