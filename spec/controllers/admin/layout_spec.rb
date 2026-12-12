# frozen_string_literal: true

require "rails_helper"

RSpec.describe AdminController, type: :controller do
  include SessionSupport
  include AdminUiParityHelpers
  render_views

  let(:admin) { create(:user, :make_admin) }

  before { create_session(admin, verified: true) }

  describe "the layout" do
    before { Flipper.enable(Admin::SidebarLayout::FLAG, admin) }

    it "links to Flipper and the receipts inbox" do
      get :events

      hrefs = page.css("a").map { |a| a["href"] }
      expect(hrefs).to include(flipper_path, my_inbox_path)
    end

    it "loads the nav for the current page title" do
      get :events

      frame = page.at_css("turbo-frame#admin_nav")
      expect(frame["src"]).to eq(nav_admin_index_path(title: "Organizations"))
      expect(frame["target"]).to eq("_top")
    end

    it "serves the sidebar nav to the nav frame" do
      allow_any_instance_of(Admin::SidebarNav::Item).to receive(:count).and_return(0)

      get :nav, params: { title: "Organizations" }

      frame = page.at_css("turbo-frame#admin_nav")
      expect(frame["target"]).to eq("_top")
      expect(frame.css("[data-nav-group-header]").map(&:text)).to eq(["Money", "Organizations & People"])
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
      expect(scope.at_css("#admin_nav_links a[href='#{flipper_path}']")).to be_present
    end
  end

  describe "with the sidebar flag off" do
    it "renders the old top-nav layout on admin.css" do
      get :events

      expect(page.at_css("link[rel=stylesheet][href*='admin']")).to be_present
      expect(page.at_css("aside#sidebar")).to be_nil
      expect(page.at_css("turbo-frame#admin_nav")["target"]).to be_nil
    end

    it "serves the old nav markup to the nav frame" do
      get :nav, params: { title: "Organizations" }

      expect(page.at_css("turbo-frame#admin_nav")["target"]).to be_nil
      expect(page.at_css("turbo-frame#admin_nav .nav-row")).to be_present
    end

    it "keeps the old nav sections" do
      allow_any_instance_of(Admin::Nav::Item).to receive(:count).and_return(0)

      get :nav, params: { title: "Organizations" }

      sections = page.css("turbo-frame#admin_nav button.nav-item").map { |b| b.text.squish.sub(/ \d+\z/, "") }
      expect(sections).to eq(["Spending", "Ledger", "Incoming Money", "Organizations", "Payroll", "Misc"])
    end
  end
end
