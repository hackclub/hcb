# frozen_string_literal: true

require "rails_helper"

RSpec.describe GovernanceService::Admin::Transfer::Approval do
  # Shared: each example's approval attempts roll back with it.
  let_it_be(:limit) { create(:governance_admin_transfer_limit, amount_cents: 1_000_00) }
  let(:admin) { limit.user }
  # A wire looks its bank's country up when saved; WebMock clears stubs after
  # each example, so the stub is set here and again below.
  let_it_be(:transfer) do
    stub_bank_country
    create(:wire, event: create(:event, :with_positive_balance))
  end

  def stub_bank_country
    stub_request(:get, "https://api.column.com/institutions/DEUTDEDB")
      .to_return_json(status: 200, body: { country_code: "DE" })
  end

  before { stub_bank_country }

  def approve(amount_cents)
    described_class.new(transfer:, amount_cents:, user: admin).ensure_may_approve!
  end

  def attempts
    transfer.approval_attempts.order(:created_at)
  end

  it "re-approves without using more of the limit when the amount doesn't increase" do
    approve(400_00)
    approve(400_00)
    approve(300_00)

    expect(attempts.map(&:result)).to eq(%w[approved redundantly_approved redundantly_approved])
    expect(limit.reload.used_amount_cents).to eq(400_00)
  end

  it "checks only the increase against the remaining limit when the amount goes up" do
    approve(400_00)
    approve(900_00)

    expect(attempts.map(&:result)).to eq(%w[approved approved])
    expect(limit.reload.used_amount_cents).to eq(900_00)
  end

  it "denies an increase that exceeds the remaining limit" do
    approve(400_00)

    expect { approve(1_100_00) }.to raise_error(Governance::Admin::Transfer::ApprovalAttempt::DeniedError)
    expect(attempts.last).to be_denied
    expect(limit.reload.used_amount_cents).to eq(400_00)
  end

  it "counts the full amount as used when the earlier approval is outside the window" do
    travel_to(2.days.ago) { approve(400_00) }

    # Only the $500 increase is checked against the limit...
    approve(900_00)

    # ...but only the newer attempt is in the window, so all of it counts.
    expect(attempts.map(&:result)).to eq(%w[approved approved])
    expect(limit.reload.used_amount_cents).to eq(900_00)
  end
end
