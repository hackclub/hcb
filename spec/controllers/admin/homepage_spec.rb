# frozen_string_literal: true

require "rails_helper"

RSpec.describe AdminController, type: :controller do
  include SessionSupport
  render_views

  let_it_be(:admin) { create(:user, :make_admin) }

  before { create_session(admin, verified: true) }

  def ledger_item(amount_cents, event:, memo: "Bake sale", datetime: Time.current, linked_object_type: nil)
    item = create(:ledger_item)
    Ledger::Mapping.create!(ledger: event.ledger, ledger_item: item, on_primary_ledger: true)
    # After mapping, which refreshes the item's cached columns.
    item.update_columns(amount_cents:, memo:, datetime:, linked_object_type:, status: "settled", ct_count: 1)
    item
  end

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
      [12_00, -5_00, 3_00].each { |amount_cents| ledger_item(amount_cents, event:) }

      get :index

      expect(controller.instance_variable_get(:@raised_total)).to eq(15_00)
      expect(controller.instance_variable_get(:@spent_total)).to eq(5_00)
      expect(controller.instance_variable_get(:@raised_series).last).to eq(date: Date.current.iso8601, value: 15_00)
    end

    it "shows all-time transaction volume, as the old admin tools page did" do
      ledger_item(-7_00, event: create(:event), datetime: 1.year.ago)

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
      expect(Nokogiri::HTML(response.body).css("ul.comments > li").size).to eq([renderable, AdminController::RECENT_ACTIVITY_LIMIT].min)
    end

    it "still fills the card when the newest activities' records were deleted" do
      limit = AdminController::RECENT_ACTIVITY_LIMIT
      older = Array.new(limit) { PublicActivity::Activity.create!(trackable: create(:event), key: "event.create") }
      Array.new(limit) { PublicActivity::Activity.create!(trackable: create(:event), key: "event.create") }
           .each { |orphan| orphan.update_columns(trackable_id: 0) }

      get :index

      expect(controller.instance_variable_get(:@activities)).to eq(older.reverse)
      expect(Nokogiri::HTML(response.body).css("ul.comments > li").size).to eq(limit)
    end

    it "lists the latest revenue and expenses across HCB" do
      event = create(:event, name: "Orpheus Hacks")
      { "Bake sale" => 40_00, "Pizza" => -12_00, "Old pizza" => -3_00 }.each_with_index do |(memo, amount_cents), i|
        ledger_item(amount_cents, event:, memo:, datetime: i.days.ago)
      end

      get :index

      expect(controller.instance_variable_get(:@recent_revenue).map(&:memo)).to eq(["Bake sale"])
      expect(controller.instance_variable_get(:@recent_expenses).map(&:memo)).to eq(["Pizza", "Old pizza"])
      expect(response.body).to include("Recent revenue", "Recent expenses", "Orpheus Hacks")
    end

    it "keeps card refunds, repayments and transfers between organizations out of the lists" do
      event = create(:event)
      ledger_item(40_00, event:, memo: "Bake sale")
      ledger_item(21_76, event:, memo: "AMAZON refund", linked_object_type: "CardCharge")
      ledger_item(50_00, event:, memo: "Transfer in", linked_object_type: "Disbursement::Incoming")
      ledger_item(-12_00, event:, memo: "Pizza", linked_object_type: "CardCharge")
      ledger_item(-50_00, event:, memo: "Transfer out", linked_object_type: "Disbursement::Outgoing")
      repaying = ledger_item(9_00, event:, memo: "Paid back")
      allow(Repayment).to receive(:received_ledger_items).and_return(Ledger::Item.where(id: repaying.id))

      get :index

      expect(controller.instance_variable_get(:@recent_revenue).map(&:memo)).to eq(["Bake sale"])
      expect(controller.instance_variable_get(:@recent_expenses).map(&:memo)).to eq(["Pizza"])

      pizza = Nokogiri::HTML(response.body).at_xpath("//a[contains(., 'Pizza')]")
      expect(pizza["href"]).to eq(ledger_item_path(controller.instance_variable_get(:@recent_expenses).first))
      expect(pizza.at_css(".tabular-nums")["class"]).to include("error")
    end

    it "lists recently active users once each, newest first, ignoring impersonated sessions" do
      alice = create(:user, full_name: "Alice Active")
      bob = create(:user, full_name: "Bob Busy")
      create(:user_session, user: alice, last_seen_at: 2.hours.ago)
      create(:user_session, user: alice, last_seen_at: 5.minutes.ago)
      create(:user_session, user: bob, last_seen_at: 1.hour.ago)
      create(:user_session, user: create(:user), impersonated_by: admin, last_seen_at: 1.minute.ago)

      get :index

      # The signed-in admin's own session may count too.
      expect(controller.instance_variable_get(:@recently_active_users).map(&:first) - [admin]).to eq([alice, bob])
      expect(response.body).to include("Alice Active", "Bob Busy")
      link = Nokogiri::HTML(response.body).at_css("a[href='#{admin_user_path(alice)}']")
      expect(link["data-popover-frame-id"]).to eq("user_admin_#{alice.id}")
      expect(link["data-popover-size"]).to eq("lg")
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
    let_it_be(:admin) { create(:user, :make_admin) }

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

RSpec.describe AdminController, type: :controller do
  include SessionSupport
  render_views

  describe "#task_size" do
    let_it_be(:admin) { create(:user, :make_admin) }

    before do
      create_session(admin, verified: true)
      allow_any_instance_of(described_class).to receive(:pending_task).and_return(AdminController::TASK_SIZE_UNAVAILABLE)
    end

    it "shows a count that couldn't load as a question mark in the admin redesign" do
      Flipper.enable(Admin::SidebarLayout::FLAG, admin)

      get :task_size, params: { task_name: "pending_stickers_airtable" }

      badge = Nokogiri::HTML(response.body).at_css("turbo-frame#pending_stickers_airtable .badge")
      expect(badge.text).to eq("?")
      expect(badge["aria-label"]).to eq("Couldn't load this count")
    end

    it "still shows the sentinel count without it" do
      get :task_size, params: { task_name: "pending_stickers_airtable" }

      expect(Nokogiri::HTML(response.body).at_css("turbo-frame#pending_stickers_airtable .badge").text).to eq("9999")
    end
  end
end
