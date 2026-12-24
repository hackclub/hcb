# frozen_string_literal: true

require "rails_helper"

RSpec.describe Employee::Payment, type: :model do
  let(:employee) { Employee.create!(event: create(:event), entity: create(:user)) }

  describe "amount" do
    it "must be greater than zero" do
      expect(employee.payments.build(title: "Hours", amount: "0.01")).to be_valid

      ["0", "-5", "", nil].each do |amount|
        expect(employee.payments.build(title: "Hours", amount:)).not_to be_valid, "expected #{amount.inspect} to be invalid"
      end
      expect(employee.payments.build(title: "Hours")).not_to be_valid
    end

    it "doesn't stop an existing payment from being rejected" do
      payment = employee.payments.create!(title: "Hours", amount_cents: 50_00)
      payment.update_column(:amount_cents, 0)

      payment.reload.update!(reviewed_by: create(:user))
      payment.mark_rejected!

      expect(payment.reload).to be_rejected
    end
  end

  describe "#mark_approved!" do
    let(:payment) { employee.payments.create!(title: "Hours", amount_cents: 50_00, reviewed_by: create(:user)) }

    it "approves a submitted payment" do
      payment.mark_approved!

      expect(payment.reload).to be_approved
      expect(payment.approved_at).to be_present
    end

    it "is refused while the organization is frozen" do
      employee.event.update!(financially_frozen: true)

      expect { payment.mark_approved! }.to raise_error(AASM::InvalidTransition)
      expect(payment.reload).to be_submitted
    end
  end
end
