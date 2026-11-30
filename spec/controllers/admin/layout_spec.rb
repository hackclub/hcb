# frozen_string_literal: true

require "rails_helper"

RSpec.describe AdminController, type: :controller do
  include SessionSupport
  include AdminUiParityHelpers
  render_views

  before { create_session(create(:user, :make_admin), verified: true) }

  describe "the layout" do
    it "links to Flipper, Blazer and the receipts inbox" do
      get :events

      hrefs = page.css("a").map { |a| a["href"] }
      expect(hrefs).to include(flipper_path, blazer_path, my_inbox_path)
    end

    it "loads the nav for the current page title" do
      get :events

      frame = page.at_css("turbo-frame#admin_nav")
      expect(frame["src"]).to eq(nav_admin_index_path(title: "Organizations"))
      expect(frame["target"]).to eq("_top")
    end
  end
end
