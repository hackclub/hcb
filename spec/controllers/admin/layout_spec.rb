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

    it "renders the sidebar expanded by default" do
      get :events

      expect(page.at_css("main.admin-app")["class"]).not_to include("admin-app--sidebar-collapsed")
    end

    it "renders the sidebar collapsed when the admin collapsed it" do
      request.cookies[:admin_sidebar_collapsed] = "1"
      get :events

      expect(page.at_css("main.admin-app")["class"]).to include("admin-app--sidebar-collapsed")
    end

    it "has a search field that filters the sidebar links" do
      get :events

      scope = page.at_css("[data-controller~='admin-nav-search']")
      input = scope.at_css("input[type=search][data-admin-nav-search-target=input]")
      expect(input["aria-controls"]).to eq("admin_nav_links")
      expect(scope.at_css("#admin_nav_links turbo-frame#admin_nav")).to be_present
      expect(scope.at_css("#admin_nav_links a[href='#{blazer_path}']")).to be_present
    end
  end
end
