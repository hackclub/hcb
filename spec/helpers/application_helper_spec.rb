# frozen_string_literal: true

require "rails_helper"

RSpec.describe ApplicationHelper, type: :helper do
  describe "#external_url" do
    it "passes through http(s) URLs" do
      expect(helper.external_url("https://dashboard.stripe.com/invoices/in_123")).to eq("https://dashboard.stripe.com/invoices/in_123")
      expect(helper.external_url("http://example.com")).to eq("http://example.com")
    end

    it "escapes the URL so it's safe to use as an href" do
      expect(helper.external_url("https://example.com/?a=1&b=2")).to eq("https://example.com/?a=1&amp;b=2")
    end

    it "refuses anything that isn't a plain http(s) URL" do
      expect(helper.external_url("javascript:alert(1)")).to be_nil
      expect(helper.external_url("data:text/html,<script>alert(1)</script>")).to be_nil
      expect(helper.external_url("/admin/events")).to be_nil
      expect(helper.external_url("http://exa mple.com")).to be_nil
      expect(helper.external_url(nil)).to be_nil
      expect(helper.external_url("")).to be_nil
      expect(helper.external_url("https:")).to be_nil
      expect(helper.external_url("http:///path")).to be_nil
    end
  end

  describe "#render_address" do
    def address(**overrides)
      OpenStruct.new(
        address_line1: "15 Falls Road",
        address_line2: "Suite 4",
        address_city: "Shelburne",
        address_state: "VT",
        address_postal_code: "05482",
        **overrides
      )
    end

    it "puts each part of the address on its own line" do
      expect(helper.render_address(address)).to eq("<span>15 Falls Road<br>Suite 4<br>Shelburne, VT, 05482</span>")
    end

    it "leaves no empty line when line 2 is missing" do
      [nil, "", " "].each do |line2|
        expect(helper.render_address(address(address_line2: line2))).to eq("<span>15 Falls Road<br>Shelburne, VT, 05482</span>")
      end
    end

    it "escapes markup in every field" do
      [:address_line1, :address_line2, :address_city, :address_state, :address_postal_code].each do |field|
        html = helper.render_address(address(field => "<img src=x> <b class=fixed>Bold</b>"))

        expect(html).to include("&lt;img src=x&gt; &lt;b class=fixed&gt;Bold&lt;/b&gt;")
        expect(Nokogiri::HTML5.fragment(html).css("*").map(&:name).uniq).to eq(["span", "br"])
      end
    end

    it "escapes an ampersand only once" do
      expect(helper.render_address(address(address_line1: "Falls & Main"))).to start_with("<span>Falls &amp; Main<br>")
    end
  end

  describe "#admin_inspectable_fields" do
    it "leaves out fields Lockbox decrypts" do
      ach_transfer = create(:ach_transfer, event: create(:event, :with_positive_balance), bank_name: "Orpheus Savings")

      fields = helper.admin_inspectable_fields(AchTransfer.find(ach_transfer.id))

      expect(fields).not_to include("account_number", "routing_number")
      expect(fields).to include("id" => ach_transfer.id, "bank_name" => "Orpheus Savings")
    end
  end

  describe "#dropdown_button" do
    def render_dropdown_button(name)
      html = helper.form_with(url: "/comments") do |form|
        helper.dropdown_button(
          form:,
          name: "comment_target",
          button_icon: "send",
          options: [
            ["Share with #{name}", "shared", "Only visible to #{name}"],
            ["Add comment", "private", "Only visible to you"]
          ],
          template: ->(value) { value == "shared" ? "Share with #{name}" : "Add comment" }
        )
      end

      Nokogiri::HTML5.fragment(html)
    end

    it "shows names as text, not HTML" do
      name = %(Seas <img src="https://example.com/t.gif"> <b class="fixed">& Orpheus's</b>)
      fragment = render_dropdown_button(name)

      expect(fragment.css("img, b")).to be_empty
      expect(fragment.at_css(".dropdown-button__menu strong").text).to eq("Share with #{name}")
      expect(fragment.at_css(".dropdown-button__menu p").text).to eq("Only visible to #{name}")
      expect(fragment.at_css("[data-dropdown-button-target='text']").text).to eq("Share with #{name}")
      expect(fragment.at_css("input[type='radio']")["data-label"]).to eq("Share with #{name}")
    end

    it "keeps each label tied to its radio button" do
      fragment = render_dropdown_button("Orpheus")

      radios = fragment.css("input[type='radio']")
      expect(radios.map { |radio| [radio["name"], radio["value"]] }).to eq([["comment_target", "shared"], ["comment_target", "private"]])
      expect(fragment.css(".dropdown-button__menu label").map { |label| label["for"] }).to eq(radios.map { |radio| radio["id"] })
    end
  end
end
