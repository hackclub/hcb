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

    it "shows all-time transaction volume, as the old admin tools page did" do
      ct = create(:canonical_transaction, amount_cents: -7_00, date: 1.year.ago)
      create(:canonical_event_mapping, canonical_transaction: ct, event: create(:event))

      get :index

      expect(controller.instance_variable_get(:@transaction_volume)).to eq(7_00)
      expect(response.body).to include("in transactions &amp; counting")
    end

    it "keeps the Airtable and external tools in the sidebar, not on the homepage" do
      get :index

      page = Nokogiri::HTML(response.body)
      expect(page.css("h2").map(&:text)).not_to include("Airtable and external tools")
      expect(page.at_css("#sidebar turbo-frame#pending_disputed_transactions_airtable[loading=lazy]")).to be_present
    end

    it "keeps the old Contacts and Plaid bank accounts pages linked" do
      get :index

      page = Nokogiri::HTML(response.body)
      expect(page.at_css("a[href='#{sponsors_path}']")).to be_present
      expect(page.at_css("a[href='#{bank_accounts_path}']")).to be_present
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

    it "still fills the card when the newest activities' records were deleted" do
      older = Array.new(8) { PublicActivity::Activity.create!(trackable: create(:event), key: "event.create") }
      Array.new(8) { PublicActivity::Activity.create!(trackable: create(:event), key: "event.create") }
           .each { |orphan| orphan.update_columns(trackable_id: 0) }

      get :index

      expect(controller.instance_variable_get(:@activities)).to eq(older.reverse)
      expect(Nokogiri::HTML(response.body).css("ul.comments > li").size).to eq(8)
    end

    it "says so when there's no recent activity to show" do
      PublicActivity::Activity.delete_all

      get :index

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("No recent activity")
      expect(Nokogiri::HTML(response.body).at_css("ul.comments")).to be_nil
    end
  end
end

RSpec.describe StaticPagesController, type: :controller do
  include SessionSupport

  describe "#admin_tools" do
    let(:admin) { create(:user, :make_admin) }

    before { create_session(admin, verified: true) }

    it "redirects to the admin homepage with the admin redesign" do
      Flipper.enable(Admin::SidebarLayout::FLAG, admin)

      get :admin_tools

      expect(response).to redirect_to("/admin/home")
    end

    it "still renders the old admin tools page without it" do
      get :admin_tools

      expect(response).to have_http_status(:ok)
    end
  end
end
