# frozen_string_literal: true

require "rails_helper"

# Payments of an organization wait for each other, so the next one reads the
# balance as soon as the transaction of the one before commits. By then that
# payment has to count.
RSpec.describe Event, "#lock_balance!", type: :model do
  let(:event) { create(:event, :card_grant_event, :with_positive_balance) }
  let(:user) { create(:user) }

  let(:check) { { user:, memo: "Supplies", payment_for: "Supplies", recipient_name: "Ada", recipient_email: "ada@example.com", address_line1: "1 Main St", address_city: "Shelburne", address_state: "VT", address_zip: "05482" } }

  def balance = Event.find(event.id).balance_available_v2_cents

  def spent_before_commit
    before = balance
    ActiveRecord::Base.transaction do
      yield
      return before - balance
    end
  end

  before { allow(ColumnService).to receive(:get).and_return({}) }

  it "counts a payment before its transaction commits" do
    grant = create(:card_grant, event:, sent_by: user, amount_cents: 20_00)

    expect(spent_before_commit { create(:card_grant, event:, sent_by: user, amount_cents: 10_00) }).to eq(10_00)
    expect(spent_before_commit { grant.topup!(amount_cents: 5_00, topped_up_by: user) }).to eq(5_00)
    expect(spent_before_commit { grant.withdraw!(amount_cents: 5_00, withdrawn_by: user) }).to eq(-5_00)
    expect(spent_before_commit { create(:ach_transfer, event:, amount: 10_00) }).to eq(10_00)
    expect(spent_before_commit { event.increase_checks.create!(**check, amount: 10_00) }).to eq(10_00)
    expect(spent_before_commit { create(:wire, event:, amount_cents: 500_00, currency: "USD") }).to eq(500_00)
    expect(spent_before_commit { DisbursementService::Create.new(source_event_id: event.id, destination_event_id: create(:event).id, name: "Gift", amount: "10.00", requested_by_id: user.id, transfer_type: "transfer").run }).to eq(10_00)
  end

  it "doesn't trust a balance that was read before" do
    ActiveRecord::Base.cache do
      event.balance_available_v2_cents
      create(:ach_transfer, event: Event.find(event.id), amount: 10_00)

      expect { event.lock_balance! }.to change(event, :balance_available_v2_cents).by(-10_00)
    end
  end

  context "when the money was spent after the balance was read" do
    before do
      event.balance_available_v2_cents
      create(:ach_transfer, event: Event.find(event.id), amount: 900_00)
    end

    def errors_of(payment) = payment.tap(&:validate).errors.full_messages

    it "refuses an ACH transfer" do
      expect(errors_of(build(:ach_transfer, event:, amount: 200_00))).to include(/don't have enough money/)
    end

    it "refuses a check" do
      expect(errors_of(event.increase_checks.build(**check, amount: 200_00))).to include(/don't have enough money/)
    end

    it "refuses a wire" do
      expect(errors_of(build(:wire, event:, amount_cents: 500_00))).to include(/don't have enough money/)
    end
  end
end
