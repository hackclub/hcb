# frozen_string_literal: true

require "rails_helper"

RSpec.describe CommentsHelper do
  let_it_be(:disbursement) { create(:disbursement) }
  let_it_be(:outgoing_item) { create(:ledger_item, linked_object: disbursement.outgoing_disbursement) }

  describe "#disbursement_side_of" do
    it "is the side of the transfer a ledger item or an HCB code is on" do
      expect(helper.disbursement_side_of(outgoing_item)).to eq(disbursement.outgoing_disbursement)
      expect(helper.disbursement_side_of(disbursement.incoming_disbursement.local_hcb_code)).to eq(disbursement.incoming_disbursement)
    end

    it "is nil off a transfer" do
      expect(helper.disbursement_side_of(create(:ledger_item))).to be_nil
    end
  end

  describe "#shared_commentable_label" do
    it "names the other side of a transfer" do
      expect(helper.shared_commentable_label(outgoing_item)).to eq(disbursement.outgoing_disbursement.counterparty_label)
    end

    it "names the payee of a payment" do
      payment = build_stubbed(:payment)
      allow(payment).to receive(:payee).and_return(instance_double(Payee, display_name: "Orpheus Studios"))
      payout_item = create(:ledger_item)
      allow(payout_item).to receive(:shared_commentable).and_return(payment)

      expect(helper.shared_commentable_label(payout_item)).to eq("Orpheus Studios")
    end

    it "is nil when comments aren't shared with anyone" do
      expect(helper.shared_commentable_label(create(:ledger_item))).to be_nil
    end
  end
end
