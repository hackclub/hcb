# frozen_string_literal: true

require "rails_helper"

RSpec.describe "public_activity/receipt/_unlinked" do
  let(:owner) { create(:user, full_name: "Remy Remover") }
  let(:ledger_item) { create(:canonical_pending_transaction, memo: "Figma subscription").local_hcb_code.reload.ledger_item }

  before do
    def view.current_user = nil
  end

  def render_activity(current_user)
    activity = PublicActivity::Activity.create!(trackable: ledger_item, key: "receipt.unlinked", owner:)
    render partial: "public_activity/receipt/unlinked", locals: { activity:, p: {}, current_user: }
    Nokogiri::HTML(rendered)
  end

  it "says the receipt went back to the mover's bin, and links the transaction" do
    html = render_activity(create(:user))

    expect(html.text.squish).to include("Remy Remover moved a receipt from Figma subscription back to their receipt bin")
    expect(html.css("a").map { |a| a["href"] }).to include(ledger_item_path(ledger_item))
  end

  it "says \"your\" to the mover" do
    html = render_activity(owner)

    expect(html.text.squish).to include("You moved a receipt from Figma subscription back to your receipt bin")
  end
end
