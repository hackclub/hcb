# frozen_string_literal: true

require "rails_helper"

RSpec.describe "admin/_flash" do
  def toasts
    Nokogiri::HTML.fragment(rendered).css("article.flash--toast")
  end

  it "links a success message to its success_link, without showing the link as its own toast" do
    flash[:success] = "Mapped transaction #1 to Some Org."
    flash[:success_link] = "/admin/1/transaction"

    render partial: "admin/flash", variants: [:sidebar]

    expect(toasts.size).to eq(1)
    link = toasts.first.at_css("a")
    expect(link.text).to eq("Mapped transaction #1 to Some Org.")
    expect(link["href"]).to eq("/admin/1/transaction")
  end

  it "shows a success message as plain text without a success_link" do
    flash[:success] = "Saved."

    render partial: "admin/flash", variants: [:sidebar]

    expect(toasts.size).to eq(1)
    expect(toasts.first.at_css("a")).to be_nil
    expect(toasts.first.text.squish).to eq("Saved.")
  end
end
