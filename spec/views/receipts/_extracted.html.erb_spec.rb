# frozen_string_literal: true

require "rails_helper"

RSpec.describe "receipts/_extracted" do
  def merchant_link(url)
    receipt = build_receipt(url)
    render partial: "receipts/extracted", locals: { receipt: }

    expect(rendered).to include("Ace Hardware")
    Capybara.string(rendered).first("a", text: "Ace Hardware", minimum: 0)
  end

  def build_receipt(url)
    Receipt.new(
      id: 1,
      data_extracted: true,
      extracted_card_last4: "4242",
      extracted_merchant_name: "Ace Hardware",
      extracted_merchant_url: url
    )
  end

  it "links the merchant's name to an http(s) URL" do
    link = merchant_link("https://acehardware.com/stores?id=1")

    expect(link[:href]).to eq("https://acehardware.com/stores?id=1")
    expect(link[:target]).to eq("_blank")
  end

  # The URL is whatever the model read off the receipt, so an uploader controls it.
  [
    "javascript:alert(1)",
    "JavaScript:alert(1)",
    " javascript:alert(1)",
    "java\nscript:alert(1)",
    "data:text/html,<script>alert(1)</script>",
    "data:text/html;base64,PHNjcmlwdD5hbGVydCgxKTwvc2NyaXB0Pg==",
    "https://ace hardware.com"
  ].each do |url|
    it "shows the merchant's name without a destination for #{url.inspect}" do
      expect(merchant_link(url)&.[](:href)).to be_nil
    end
  end

  it "shows the merchant's name when there's no URL" do
    expect(merchant_link(nil)).to be_nil
  end
end
