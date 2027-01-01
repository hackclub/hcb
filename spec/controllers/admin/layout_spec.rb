# frozen_string_literal: true

require "rails_helper"

RSpec.describe AdminController, type: :controller do
  include SessionSupport
  include AdminFormContractHelpers
  render_views

  let_it_be(:admin) { create(:user, :make_admin) }

  before { create_session(admin, verified: true) }

  describe "the layout" do
    it "links to Flipper and Blazer under Resources" do
      get :events

      group = page.css("#admin_nav_links > .dock").find { |dock| dock.at_css("[data-nav-group-header]")&.text == "Resources" }
      # Direct links only: the tool sections below them are collapsible <details>.
      resources = group.xpath("./a[contains(@class, 'dock__item')]").map { |a| [a["href"], a.at_css(".dock__item-label").text] }
      expect(resources).to eq([[flipper_path, "Flipper"], [blazer_path, "Blazer"]])
    end

    it "loads application.js without the admin bundle, which repeats it" do
      get :events

      scripts = page.css("script[src]").map { |script| script["src"] }
      expect(scripts).to include(a_string_matching(/\/application(-\h+)?\.js/))
      expect(scripts).not_to include(a_string_matching(/\/admin(-\h+)?\.js/))
    end

    it "loads the nav for the current page title" do
      get :events

      frame = page.at_css("turbo-frame#admin_nav")
      expect(frame["src"]).to eq(nav_admin_index_path(title: "Organizations"))
      expect(frame["target"]).to eq("_top")
    end

    it "serves the nav to the nav frame" do
      allow_any_instance_of(Admin::Nav::Item).to receive(:count).and_return(0)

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
end
