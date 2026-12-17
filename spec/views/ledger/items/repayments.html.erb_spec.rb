# frozen_string_literal: true

require "rails_helper"

RSpec.describe "ledger/items/_repayments" do
  let(:event) { create(:event) }
  let(:expense) { create(:canonical_transaction, event:, amount_cents: -100_00) }
  let(:income) { create(:canonical_transaction, event:, amount_cents: 100_00) }

  # View specs have no controller behind `allowed_to?`.
  before do
    without_partial_double_verification do
      allow(view).to receive(:allowed_to?).and_return(true)
    end
  end

  context "when a transfer was split" do
    include_context "a splittable transfer"

    let(:user) { create(:organizer_position, event:, role: :member).user }
    let(:reversal) { split.first }
    let(:repayment) { split.second }

    before { split }

    it "links the active set on the original while in review" do
      create(:disbursement, :rejected, repayment_split_of: original, name: "Old attempt")

      render partial: "ledger/items/repayments", locals: { ledger_item: incoming_item }

      expect(rendered).to include("Repayment split", "In review:", "and 2 repayments")
      expect(rendered).to include(ledger_item_path(reversal.outgoing_disbursement.ledger_item))
      expect(rendered).to include(ledger_item_path(repayment.incoming_disbursement.ledger_item))
      expect(rendered).not_to include("Old attempt", "Replaced by")
    end

    it "lists the approved replacements and reversal on the original" do
      original.repayment_split_transfers.update_all(aasm_state: "pending")

      render partial: "ledger/items/repayments", locals: { ledger_item: incoming_item }

      expect(rendered).to include("Replaced by", "2 repayments", "reversed by", reversal.name, repayment.name)
    end

    it "links the original and repayments from the reversal" do
      render partial: "ledger/items/repayments", locals: { ledger_item: reversal.outgoing_disbursement.ledger_item }

      expect(rendered).to include("Reverses", "split into 2 repayments", ledger_item_path(incoming_item), repayment.name)
    end

    it "shows what a repayment replaces alongside what it repays" do
      render partial: "ledger/items/repayments", locals: { ledger_item: repayment.incoming_disbursement.ledger_item }

      expect(rendered).to include("Replaces", ledger_item_path(incoming_item), "part of 2 repayments", reversal.name, "Repays", ledger_item_path(pizza))
    end

    [1, 2].each do |number|
      context "with #{number} repayment(s) and a remainder" do
        let(:tape) { create(:canonical_transaction, event:, amount_cents: -20_00, memo: "Tape").ledger_item }
        let(:split_expenses) { number == 1 ? [pizza] : [pizza, tape] }
        let(:remainder) { split.last }
        let(:count) { number == 1 ? "1 repayment" : "2 repayments" }
        let(:names) { split[1...-1].map(&:name).join(", ") }

        def detail(ledger_item)
          render partial: "ledger/items/repayments", locals: { ledger_item: }
          Nokogiri::HTML.fragment(rendered).at_css("p").text.squish
        end

        it "includes the remainder in the original's review row" do
          expect(detail(incoming_item)).to eq("Repayment split In review: #{reversal.name}, #{count} (#{names}), and #{remainder.name}")
          expect(rendered).to include(ledger_item_path(remainder.incoming_disbursement.ledger_item))
        end

        it "lists the remainder after approval" do
          original.repayment_split_transfers.update_all(aasm_state: "pending")

          expect(detail(incoming_item)).to eq("Replaced by #{count} (#{names}) and #{remainder.name}, reversed by #{reversal.name}")
        end

        it "distinguishes the remainder from repayments on the reversal" do
          expect(detail(reversal.outgoing_disbursement.ledger_item)).to eq("Reverses Supplies (split into #{count}: #{names}; plus #{remainder.name})")
        end

        it "links the remainder on a repayment" do
          prefix = number == 1 ? "with" : "part of 2 repayments and"
          expect(detail(repayment.incoming_disbursement.ledger_item)).to eq("Replaces Supplies (#{prefix} #{remainder.name}, reversed by #{reversal.name})")
          expect(rendered).to include(ledger_item_path(remainder.incoming_disbursement.ledger_item))
        end

        it "links the original and reversal on the remainder" do
          expect(detail(remainder.incoming_disbursement.ledger_item)).to eq("Remainder of Supplies (after #{count}, reversed by #{reversal.name})")
          expect(rendered).to include(ledger_item_path(incoming_item), ledger_item_path(reversal.outgoing_disbursement.ledger_item))
        end
      end
    end

    it "leaves the original alone when the split was rejected" do
      reversal.reject_group!

      render partial: "ledger/items/repayments", locals: { ledger_item: incoming_item }

      expect(rendered.strip).to be_empty
    end

    it "shows only the rejection on the reversal of a second rejected attempt" do
      reversal.reject_group!
      retry_split = RepaymentService::Split.new(ledger_item: incoming_item.reload, repaid_ledger_item_hashids: [pizza.hashid, tape.hashid], created_by: user).run
      retry_split.first.reject_group!

      render partial: "ledger/items/repayments", locals: { ledger_item: retry_split.first.outgoing_disbursement.ledger_item.reload }

      expect(Nokogiri::HTML.fragment(rendered).text.squish).to eq("Rejected repayment split Supplies was not changed.")
    end

    %w[rejected errored].each do |state|
      it "shows no live expense or replacement links when a repayment is #{state}" do
        reversal.review_group.update_all(aasm_state: state)

        render partial: "ledger/items/repayments", locals: { ledger_item: repayment.incoming_disbursement.ledger_item.reload }

        expect(Nokogiri::HTML.fragment(rendered).text.squish).to eq("Rejected repayment split Supplies was not changed.")
      end
    end

    it "hides transfer names and links without permission" do
      without_partial_double_verification do
        allow(view).to receive(:allowed_to?).with(:show?, anything).and_return(false)
      end

      render partial: "ledger/items/repayments", locals: { ledger_item: incoming_item }

      expect(rendered).to include("A transaction in #{event.name}")
      expect(rendered).not_to include("href=", reversal.name, repayment.name)
    end
  end

  context "when the repayment was marked between two transactions on the ledger" do
    before do
      RepaymentService::Mark.new(ledger_item: income.ledger_item.reload, other_ledger_item_hashid: expense.ledger_item.reload.hashid, created_by: create(:organizer_position, event:, role: :member).user).run
    end

    it "links the expense to the income that repaid it" do
      render partial: "ledger/items/repayments", locals: { ledger_item: expense.ledger_item.reload }

      expect(rendered).to include("Repaid by")
      expect(rendered).to include(ledger_item_path(income.ledger_item))
    end

    it "links the income to the expense it repays" do
      render partial: "ledger/items/repayments", locals: { ledger_item: income.ledger_item.reload }

      expect(rendered).to include("Repays")
      expect(rendered).to include(ledger_item_path(expense.ledger_item))
    end
  end
end
