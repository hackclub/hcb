# frozen_string_literal: true

require "rails_helper"

RSpec.describe ProsemirrorService::Renderer do
  describe ".render_html" do
    let_it_be(:event) { create(:event) }
    let_it_be(:announcement) { Announcement.create!(event:, author: create(:user), title: "Update", content: { type: "doc", content: [] }) }

    %w[DonationGoal DonationSummary HcbCode TopCategories TopMerchants TopTags TopUsers].each do |name|
      it "renders a #{name} block between the paragraphs around it" do
        block = Announcement::Block::DonationGoal.create!(announcement:)
        content = {
          "type"    => "doc",
          "content" => [
            { "type" => "paragraph", "content" => [{ "type" => "text", "text" => "Before" }] },
            { "type" => "Announcement::Block::#{name}", "attrs" => { "id" => block.id } },
            { "type" => "paragraph", "content" => [{ "type" => "text", "text" => "After" }] },
          ]
        }

        html = Nokogiri::HTML5.fragment(described_class.render_html(content, event))

        expect(html.css(".pm-content > *").map(&:name)).to eq(%w[p div p])
        expect(html.at_css(".pm-content > div > .donationGoal").text).to include("doesn't have a donation goal yet")
      end
    end
  end
end
