# frozen_string_literal: true

require "rails_helper"

RSpec.describe Payroll::InvoiceMailer, type: :mailer do
  describe "#submitted" do
    let_it_be(:manager) { create(:user) }
    let_it_be(:event) { create(:event, organizers: [manager]) }
    let_it_be(:payee) { create(:payee, event:) }
    let_it_be(:position) { create(:payroll_position, payee:, aasm_state: :onboarded) }
    let(:invoice) { position.invoices.create!(name: "Engineering hours", amount_cents: 50_00, start_date: position.start_date, end_date: position.start_date) }

    before do
      allow(User).to receive(:system_user).and_return(create(:user, email: User::SYSTEM_USER_EMAIL))
    end

    it "links the reviewer straight to the invoice's page" do
      mail = described_class.with(invoice:).submitted

      expect(mail.body.encoded).to include(payroll_invoice_url(invoice))
      expect(mail.body.encoded).not_to include(payroll_position_url(position))
    end
  end
end
