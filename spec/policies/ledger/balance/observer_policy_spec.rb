# frozen_string_literal: true

require "rails_helper"

RSpec.describe Ledger::Balance::ObserverPolicy, type: :policy do
  let(:event) { create(:event) }
  let(:user) { create(:user) }
  let(:observer) { build(:ledger_balance_observer, ledger: event.ledger, user:) }

  describe "#create?" do
    subject { described_class.new(observer, user:).apply(:create?) }

    it "is denied without access to the ledger" do
      is_expected.to eq(false)
    end

    it "is allowed for a reader of the ledger's organization" do
      create(:organizer_position, user:, event:, role: :reader)

      is_expected.to eq(true)
    end

    it "is denied for an observer belonging to someone else, even for a manager" do
      create(:organizer_position, user:, event:, role: :manager)
      observer.user = create(:user)

      is_expected.to eq(false)
    end

    it "is denied on a non-primary ledger, even for an auditor" do
      user.update!(access_level: :auditor)
      observer.ledger = create(:ledger)

      is_expected.to eq(false)
    end
  end

  describe "#destroy?" do
    it "is allowed only for the observer's own user" do
      manager = create(:user)
      create(:organizer_position, user: manager, event:, role: :manager)

      expect(described_class.new(observer, user:).apply(:destroy?)).to eq(true)
      expect(described_class.new(observer, user: manager).apply(:destroy?)).to eq(false)
      expect(described_class.new(build(:ledger_balance_observer, user: nil), user: nil).apply(:destroy?)).to eq(false)
    end
  end
end
