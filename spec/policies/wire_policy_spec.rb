# frozen_string_literal: true

require "rails_helper"

RSpec.describe WirePolicy, type: :policy do
  # A wire looks its bank's country up on Column when saved. WebMock clears
  # stubs after each example, so each shared wire stubs it where it is built.
  def stub_bank_country
    stub_request(:get, /api\.column\.com\/institutions\/.*/)
      .to_return(status: 200, body: '{"country_code": "DE"}', headers: { "Content-Type" => "application/json" })
  end

  before { stub_bank_country }

  let_it_be(:admin) { create(:user, :make_admin) }
  let_it_be(:non_admin) { create(:user) }
  let_it_be(:event) { create(:event, :with_positive_balance) }

  describe "#edit?" do
    context "when wire is pending" do
      let_it_be(:wire) { stub_bank_country && create(:wire, :pending, event: event, user: admin) }

      it "allows admin to edit" do
        expect(described_class.new(wire, user: admin).apply(:edit?)).to eq(true)
      end

      it "does not allow non-admin to edit" do
        expect(described_class.new(wire, user: non_admin).apply(:edit?)).to eq(false)
      end
    end

    context "when wire is approved" do
      let_it_be(:wire) { stub_bank_country && create(:wire, :approved, event: event, user: admin) }

      it "does not allow admin to edit" do
        expect(described_class.new(wire, user: admin).apply(:edit?)).to eq(false)
      end
    end

    context "when wire is deposited" do
      let_it_be(:wire) { stub_bank_country && create(:wire, :deposited, event: event, user: admin) }

      it "does not allow admin to edit" do
        expect(described_class.new(wire, user: admin).apply(:edit?)).to eq(false)
      end
    end
  end

  describe "#update?" do
    context "when wire is pending" do
      let_it_be(:wire) { stub_bank_country && create(:wire, :pending, event: event, user: admin) }

      it "allows admin to update" do
        expect(described_class.new(wire, user: admin).apply(:update?)).to eq(true)
      end

      it "does not allow non-admin to update" do
        expect(described_class.new(wire, user: non_admin).apply(:update?)).to eq(false)
      end
    end

    context "when wire is approved" do
      let_it_be(:wire) { stub_bank_country && create(:wire, :approved, event: event, user: admin) }

      it "does not allow admin to update" do
        expect(described_class.new(wire, user: admin).apply(:update?)).to eq(false)
      end
    end

    context "when wire is deposited" do
      let_it_be(:wire) { stub_bank_country && create(:wire, :deposited, event: event, user: admin) }

      it "does not allow admin to update" do
        expect(described_class.new(wire, user: admin).apply(:update?)).to eq(false)
      end
    end
  end
end
