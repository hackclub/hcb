# frozen_string_literal: true

require "rails_helper"

RSpec.describe AdminController, type: :controller do
  include SessionSupport
  render_views

  let(:admin) { create(:user, :make_admin) }

  before { create_session(admin, verified: true) }

  describe "#index with the sidebar flag off" do
    it "still redirects to the organizations table" do
      get :index

      expect(response).to redirect_to(events_admin_index_path)
    end
  end

  describe "#index" do
    before { Flipper.enable(Admin::SidebarLayout::FLAG, admin) }

    it "is served at /admin instead of redirecting to the organizations table" do
      expect(admin_index_path).to eq("/admin")

      get :index

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("HCB Admin")
    end

    it "is also served at /admin/home, which a cached 301 from /admin can't skip" do
      expect(home_admin_index_path).to eq("/admin/home")
      expect(Rails.application.routes.recognize_path("/admin/home")).to include(controller: "admin", action: "index")
    end

    it "links to itself from the sidebar" do
      get :index

      home = Nokogiri::HTML(response.body).at_css("a[href='/admin/home']")
      expect(home["aria-current"]).to eq("page")
    end

    it "doesn't mark Home as the current page elsewhere" do
      get :events

      home = Nokogiri::HTML(response.body).at_css("a[href='/admin/home']")
      expect(home["aria-current"]).to eq("false")
    end

    it "totals raised and spent over the last 30 days" do
      event = create(:event)
      [12_00, -5_00, 3_00].each do |amount_cents|
        ct = create(:canonical_transaction, amount_cents:, date: Date.current)
        create(:canonical_event_mapping, canonical_transaction: ct, event:)
      end

      get :index

      expect(controller.instance_variable_get(:@raised_total)).to eq(15_00)
      expect(controller.instance_variable_get(:@spent_total)).to eq(5_00)
      expect(controller.instance_variable_get(:@raised_series).last).to eq(date: Date.current.iso8601, value: 15_00)
    end

    [nil, "myself", "everyone"].each do |saved|
      it "links See all to everyone's activity without changing the saved feed (#{saved.inspect})" do
        request.cookies[:admin_activities] = saved if saved

        get :index

        html = Nokogiri::HTML(response.body)
        expect(html.at_css("a[href='#{my_activities_path(scope: "everyone")}']")).to be_present
        expect(html.at_css("form[action='#{toggle_admin_activities_path}']")).to be_nil
        expect(response.cookies["admin_activities"]).to be_nil
      end
    end

    it "renders recent activity, skipping activities whose record was deleted" do
      event = create(:event, name: "Orpheus Hacks")
      PublicActivity::Activity.create!(trackable: event, key: "event.create", owner: create(:user))
      orphan = PublicActivity::Activity.create!(trackable: create(:event), key: "event.create")
      orphan.update_columns(trackable_id: 0)

      get :index

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Orpheus Hacks")
      renderable = PublicActivity::Activity.where.not(id: orphan.id).count
      expect(renderable).to be < 8
      expect(Nokogiri::HTML(response.body).css("ul.comments > li").size).to eq(renderable)
    end
  end
end
