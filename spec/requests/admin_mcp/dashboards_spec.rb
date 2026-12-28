# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Agent dashboard pages", type: :request do
  let_it_be(:admin) { create(:user, :make_admin) }
  let_it_be(:event) { create(:event, name: "Lakeside Robotics", is_public: false) }
  let_it_be(:agent) { connect_agent(admin) }
  let_it_be(:dashboard) { AdminMcp::Dashboard.create!(user: admin, connection: agent, name: "Money <b>in</b>") }

  before_all { fund(event, 5_000_00) }

  def sign_in(user)
    session = create(:user_session, user:, expiration_at: 1.hour.from_now)
    allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(session)
  end

  def panel(sql, shows: "table") = dashboard.panels.create!(connection: agent, position: 1, title: "A panel", shows:, sql:)

  def see(panel)
    get "/admin/mcp/dashboards/#{dashboard.id}/panels/#{panel.id}"
    Capybara.string(response.body)
  end

  describe "for its person" do
    before { sign_in(admin) }

    it "lists dashboards, and loads each panel by itself" do
      panel = panel("SELECT 1")
      get "/admin/mcp/dashboards"
      expect(response.body).to include("Money &lt;b&gt;in&lt;/b&gt;")

      get "/admin/mcp/dashboards/#{dashboard.id}"
      frame = Capybara.string(response.body).find("turbo-frame[data-controller='live-frame']")
      expect(frame[:src]).to eq("/admin/mcp/dashboards/#{dashboard.id}/panels/#{panel.id}")
    end

    it "writes money as money and links each row to its record" do
      page = see(panel("SELECT name, balance_cents, uncharged_fees_cents AS owed_cents FROM organizations WHERE id = #{event.id}"))
      expect(page).to have_link("Lakeside Robotics", href: /\/#{event.slug}\z/)
      expect(page).to have_content("$5,000.00").and have_css("th", text: "Balance").and have_no_css("th", text: "Url")
    end

    it "doesn't add links to a query that has its own" do
      page = see(panel("SELECT o.name, l.name AS label, o.url FROM organizations o LEFT JOIN organizations l ON l.id = o.id WHERE o.id = #{event.id}"))
      expect(page.all("th").map(&:text)).to eq(%w[Name Label])
    end

    it "gives charts their numbers, and a table of the same" do
      page = see(panel("SELECT date_trunc('month', timestamp '2026-03-09') AS month, 12345 AS raised_cents", shows: "line"))
      props = JSON.parse(page.find("[data-react-class='admin_mcp/PanelChart']", visible: :all)["data-react-props"])
      expect(props).to include("money" => true, "overTime" => true, "series" => ["Raised"])
      expect(props["points"]).to eq([{ "label" => "Mar 1, 2026", "at" => Time.utc(2026, 3, 1).to_i * 1000, "values" => [123.45], "shown" => ["$123.45"] }])
      expect(page.find("details", visible: :all)).to have_css("td", text: "$123.45", visible: :all)
    end

    it "only links to HCB, whatever the query returns" do
      page = see(panel("SELECT 'Click' AS name, 'https://evil.example/' AS url, 'javascript:alert(1)' AS other_url, '<script>alert(1)</script>' AS text"))
      expect(page).to have_no_css("a").and have_no_css("script")
      expect(page).to have_content("javascript:alert(1)")
    end

    it "says a value is hidden" do
      sam = create(:user, birthday: Date.new(2008, 3, 9))
      page = see(panel("SELECT full_name, birthday FROM users WHERE id = #{sam.id}"))
      expect(page).to have_css("td", text: "Hidden").and have_no_content("2008")
    end

    it "says when a panel has stopped working, and shows the others" do
      page = see(panel("SELECT gone FROM organizations"))
      expect(response).to have_http_status(:ok)
      expect(page).to have_content("This panel isn't working").and have_content("no column gone")
    end

    it "says when rows are left out" do
      expect(see(panel("SELECT * FROM generate_series(1, 150) AS n"))).to have_content("Only the first 100 rows")
    end

    it "can be deleted" do
      delete "/admin/mcp/dashboards/#{dashboard.id}"
      expect(AdminMcp::Dashboard.where(user: admin)).to be_empty
    end
  end

  it "is for nobody else, staff included, and not for an agent's token" do
    panel = panel("SELECT 1")
    paths = ["/admin/mcp/dashboards/#{dashboard.id}", "/admin/mcp/dashboards/#{dashboard.id}/panels/#{panel.id}"]
    sign_in(create(:user, :make_admin))
    paths.each do |path|
      get path
      expect(response).not_to have_http_status(:ok)
    end
    delete "/admin/mcp/dashboards/#{dashboard.id}"
    expect(dashboard.reload).not_to be_deleted

    allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(nil)
    token = create(:api_token, user: admin, application: agent.application, scopes: "admin_mcp")
    paths.each do |path|
      get path, headers: { "Authorization" => "Bearer #{token.plaintext_token}" }
      expect(response).not_to have_http_status(:ok)
    end
  end
end
