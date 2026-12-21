# frozen_string_literal: true

require "rails_helper"

RSpec.describe "public_activity/receipt/_destroy" do
  let(:remover) { create(:user, full_name: "Remy Remover") }
  let(:uploader) { create(:user, full_name: "Jane Uploader") }
  let(:viewer) { create(:user) }
  let(:ledger_item) { create(:canonical_pending_transaction, memo: "Figma subscription").local_hcb_code.reload.ledger_item }

  before do
    def view.current_user = nil
  end

  def render_activity(parameters, current_user: viewer)
    activity = PublicActivity::Activity.create!(trackable: ledger_item, key: "receipt.destroy", owner: remover, parameters:)
    render partial: "public_activity/receipt/destroy", locals: { activity:, p: {}, current_user: }
    Nokogiri::HTML(rendered)
  end

  it "names the uploader when someone else removed their receipt, and links the transaction" do
    html = render_activity({ uploaded_by_id: uploader.id })

    expect(html.text.squish).to include("Remy Remover removed Jane Uploader's receipt from Figma subscription")
    expect(html.css("a").map { |a| a["href"] }).to include(ledger_item_path(ledger_item))
  end

  it "says \"a receipt\" when the remover uploaded it" do
    html = render_activity({ uploaded_by_id: remover.id })

    expect(html.text.squish).to include("Remy Remover removed a receipt from Figma subscription")
  end

  it "says \"your receipt\" to the uploader" do
    html = render_activity({ uploaded_by_id: uploader.id }, current_user: uploader)

    expect(html.text.squish).to include("removed your receipt from Figma subscription")
  end

  it "words a lost receipt statement as withdrawing it" do
    html = render_activity({ uploaded_by_id: uploader.id, lost_receipt_statement: true })

    expect(html.text.squish).to include("removed the lost receipt statement from Figma subscription")
  end
end
