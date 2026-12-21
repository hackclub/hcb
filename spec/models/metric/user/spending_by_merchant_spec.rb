# frozen_string_literal: true

require "rails_helper"

RSpec.describe Metric::User::SpendingByMerchant do
  def top_merchant(spending) = described_class.new(metric: spending).top_merchant

  it "gives the top merchant's logo when YellowPages knows the merchant" do
    merchant = top_merchant("Figma" => 4_200, "DENESIK LLC" => 1_000)

    expect(merchant[:name]).to eq("Figma")
    expect(merchant[:icon]).to start_with("<svg")
  end

  it "gives no logo for a merchant YellowPages doesn't know" do
    expect(top_merchant("DENESIK LLC" => 4_200, "Figma" => 1_000)).to eq(name: "DENESIK LLC", icon: nil)
  end

  it "gives nothing when the user didn't spend at any merchant" do
    expect(top_merchant({})).to be_nil
    expect(top_merchant(nil)).to be_nil
  end
end
