# frozen_string_literal: true

require "rails_helper"

RSpec.describe AdminController, type: :controller do
  include SessionSupport
  render_views

  let_it_be(:admin) { create(:user, :make_admin) }

  before { create_session(admin, verified: true) }

  def create_receipt(filename: "receipt.png", user: admin, **attributes)
    Receipt.create!(user:, upload_method: :api, file: { io: file_fixture("receipt.png").open, filename: }, **attributes)
  end

  def listed_ids
    Nokogiri::HTML(response.body).css("tbody tr td:first-child").map { |td| td.text.strip.to_i }
  end

  describe "#receipts" do
    let!(:coffee) { create_receipt(filename: "coffee-shop.png", extracted_merchant_name: "Blue Bottle", extracted_total_amount_cents: 1234, extracted_invoice_number: "INV-7781") }
    let!(:hardware) { create_receipt(filename: "IMG_0042.png", extracted_merchant_url: "acehardware.com", extracted_merchant_zip_code: "05482", suggested_memo: "Plywood for the booth") }

    [true, false].each do |sidebar|
      context "#{sidebar ? "with" : "without"} the sidebar flag" do
        before { Flipper.enable(Admin::SidebarLayout::FLAG, admin) if sidebar }

        it "lists every receipt, newest first" do
          get :receipts

          expect(listed_ids).to eq([hardware.id, coffee.id])
          expect(response.body).to include("coffee-shop.png", "Blue Bottle", "$12.34", "Receipt bin")
        end
      end
    end

    {
      "the filename"          => ["img_0042", :hardware],
      "the merchant name"     => ["blue bott", :coffee],
      "the merchant URL"      => ["acehardware", :hardware],
      "the merchant zip code" => ["05482", :hardware],
      "the invoice number"    => ["inv-7781", :coffee],
      "the suggested memo"    => ["plywood", :hardware],
      "the total amount"      => ["$12.34", :coffee],
    }.each do |field, (query, match)|
      it "searches #{field}" do
        get :receipts, params: { q: query }

        expect(listed_ids).to eq([send(match).id])
      end
    end

    it "opens the uploader and an attached ledger item in popovers in the sidebar layout" do
      Flipper.enable(Admin::SidebarLayout::FLAG, admin)
      ledger_item = create(:canonical_transaction, memo: "COFFEE SHOP").local_hcb_code.reload.ledger_item
      coffee.update!(receiptable: ledger_item)

      get :receipts

      page = Nokogiri::HTML(response.body)
      uploader = page.at_css("a[href='#{admin_user_path(admin)}'][data-popover-src]")
      expect(uploader["data-popover-frame-id"]).to eq("user_admin_#{admin.id}")
      attached = page.at_css("a[href='#{ledger_item_path(ledger_item)}']")
      expect(attached["data-popover-frame-id"]).to eq(ledger_item.public_id)
    end

    # A user's admin settings only render as a popover frame in the redesign.
    it "links the uploader without a popover in the old layout" do
      get :receipts

      uploader = Nokogiri::HTML(response.body).at_css("tbody a[href='#{admin_user_path(admin)}']")
      expect(uploader).to be_present
      expect(uploader["data-popover-src"]).to be_nil
    end

    it "treats LIKE wildcards in the search literally" do
      get :receipts, params: { q: "%" }

      expect(listed_ids).to be_empty
    end

    it "filters by uploader and upload date" do
      other = create_receipt(user: create(:user))
      coffee.update_columns(created_at: 3.days.ago)

      get :receipts, params: { user_id: other.user_id }
      expect(listed_ids).to eq([other.id])

      get :receipts, params: { start_date: 1.day.ago.to_date.iso8601, end_date: Date.current.iso8601 }
      expect(listed_ids).to eq([other.id, hardware.id])
    end
  end
end
