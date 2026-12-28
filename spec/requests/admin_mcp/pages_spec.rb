# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Agent pages", type: :request do
  let_it_be(:admin) { create(:user, :make_admin, full_name: "Ada Admin") }
  let_it_be(:colleague) { create(:user, :make_admin, full_name: "Cole League") }
  let_it_be(:event) { create(:event, name: "Lakeside Robotics", is_public: false, description: "We build robots") }
  let_it_be(:other) { create(:event, name: "Northgate Makers", is_public: false) }
  let_it_be(:agent) { connect_agent(admin) }

  before_all do
    create(:governance_admin_transfer_limit, user: colleague, amount_cents: 100_000_00)
    fund(event, 5_000_00)
  end

  def sign_in(user, **)
    session = create(:user_session, user:, expiration_at: 1.hour.from_now, **)
    allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(session)
  end

  def digest = Capybara.string(response.body).find("input[name=digest]", visible: false).value

  let!(:submission) do
    submit(agent, "INSERT INTO transfers (from_organization_id, to_organization_id, amount_cents, memo) VALUES (#{event.id}, #{other.id}, 10055, '<b>Snacks</b>')", reason: "HCB says this is safe")
  end

  describe "the approval page" do
    it "stands alone: exact details, HCB's facts, and the agent's reason kept apart (A4-A6)" do
      sign_in(colleague)
      get "/admin/mcp/requests/#{submission.id}"

      page = Capybara.string(response.body)
      expect(page).to have_content("Transfer $100.55 from Lakeside Robotics to Northgate Makers")
      expect(page).to have_content("We build robots").and have_content("have never transferred money to each other")
      expect(page).to have_content("<b>Snacks</b> (chosen by the agent)", normalize_ws: true)
      expect(page.find("section[aria-label=\"The agent's reason\"]")).to have_content("HCB says this is safe").and have_content("HCB hasn't checked this")
      expect(page).to have_button("Approve")
    end

    it "runs what was approved, and shows what the approver saw afterwards" do
      sign_in(colleague)
      get "/admin/mcp/requests/#{submission.id}"
      ticks = Capybara.string(response.body).all("input[name='confirmed[]']").map(&:value)
      expect { post "/admin/mcp/requests/#{submission.id}/approve", params: { digest:, confirmed: ticks } }.to change(Disbursement, :count).by(1)

      get "/admin/mcp/requests/#{submission.id}"
      expect(response.body).to include("have never transferred money to each other", "Approved")
    end

    it "points out what changed since the agent asked" do
      sign_in(colleague)
      transfer = create(:disbursement, source_event: event, event: other, amount: 100, name: "Snacks")
      request = submit(agent, "UPDATE transfers SET state = 'approved' WHERE id = #{transfer.id}")
      transfer.update_columns(amount: 5000)

      get "/admin/mcp/requests/#{request.id}"
      expect(response.body).to include("Changed since the agent asked", "$1.00", "$50.00")
      post "/admin/mcp/requests/#{request.id}/approve", params: { digest: "old", confirmed: request.actions.ids }
      expect(transfer.reload).to be_reviewing
    end

    it "is only for people who could do it, and never while impersonating someone" do
      sign_in(create(:user))
      get "/admin/mcp/requests/#{submission.id}"
      expect(response).not_to have_http_status(:ok)
      post "/admin/mcp/requests/#{submission.id}/approve"
      expect(submission.reload).to be_waiting

      sign_in(admin, impersonated_by: colleague)
      post "/admin/mcp/requests/#{submission.id}/approve"
      expect(submission.reload).to be_waiting
    end

    it "doesn't take an agent's token" do
      token = create(:api_token, user: admin, application: agent.application, scopes: "admin_mcp")
      post "/admin/mcp/requests/#{submission.id}/approve", headers: { "Authorization" => "Bearer #{token.plaintext_token}" }
      expect(submission.reload).to be_waiting
    end

    it "tells the agent why it was rejected (A12)" do
      sign_in(colleague)
      post "/admin/mcp/requests/#{submission.id}/reject", params: { note: "Ask them for a receipt" }
      expect(query(agent, "SELECT status, decision_note, decided_by FROM requests WHERE id = #{submission.id}").rows.first.first(3)).to eq(["rejected", "Ask them for a receipt", "Cole League"])
    end
  end

  it "lists what's waiting" do
    sign_in(colleague)
    get "/admin/mcp/requests"
    expect(response.body).to include("Transfer $100.55 from Lakeside Robotics to Northgate Makers")
  end

  it "offers a way in for each app, with this server already filled in" do
    sign_in(admin)
    get "/admin/mcp/agents"

    page = Capybara.string(response.body)
    address = "http://www.example.com/admin/mcp"

    claude = Rack::Utils.parse_query(URI(page.find_link("Add to Claude")[:href]).query)
    expect(claude).to eq("modal" => "add-custom-connector", "connectorName" => "HCB Admin", "connectorUrl" => address)

    cursor = URI(page.find_link("Add to Cursor")[:href])
    expect("#{cursor.scheme}://#{cursor.host}#{cursor.path}").to eq("cursor://anysphere.cursor-deeplink/mcp/install")
    cursor = Rack::Utils.parse_query(cursor.query)
    expect(cursor["name"]).to eq("hcb-admin")
    expect(JSON.parse(Base64.strict_decode64(cursor["config"]))).to eq("url" => address)

    vscode = page.find_link("Add to VS Code")[:href]
    expect(vscode).to start_with("vscode:mcp/install?")
    expect(JSON.parse(URI.decode_www_form_component(vscode.split("?", 2).last))).to eq("name" => "hcb-admin", "type" => "http", "url" => address)

    expect(page.find("input[aria-label='Claude Code command']")[:value]).to eq("claude mcp add -s user --transport http hcb-admin #{address} && claude mcp login hcb-admin")
    expect(page.find("input[aria-label='Server address']")[:value]).to eq(address)
  end

  describe "an agent's settings" do
    it "can be changed only by its own person, and only to be stricter" do
      sign_in(colleague)
      patch "/admin/mcp/agents/#{agent.id}", params: { connection: { name: "Mine now", pretend_is_not_admin: "0" } }
      expect(agent.reload.name).to eq("Claude")

      sign_in(admin)
      patch "/admin/mcp/agents/#{agent.id}", params: { connection: { name: "Claude", pretend_is_not_admin: "1", action_rules: { create_transfer: "blocked", add_comment: "" }, record_limits: { organizations: "#{event.slug}\n#{other.id}" } } }
      expect(agent.reload).to have_attributes(pretend_is_not_admin: true, action_rules: { "create_transfer" => "blocked" }, record_limits: { "organizations" => [event.id, other.id] })

      patch "/admin/mcp/agents/#{agent.id}", params: { connection: { name: "Claude", pretend_is_not_admin: "0", record_limits: { organizations: "nothing-like-this" } } }
      expect(agent.reload.pretend_is_not_admin).to be(true)
    end

    it "shows what it did, and undoes it" do
      event.update!(risk_level: :zero)
      done = submit(agent, "UPDATE organizations SET risk_level = 'high' WHERE id = #{event.id}")
      AdminMcp::Runner.new(done).run!

      sign_in(admin)
      get "/admin/mcp/agents/#{agent.id}"
      expect(response.body).to include("risk level to high", "need approval")
      post "/admin/mcp/actions/#{done.actions.first.id}/undo"
      expect(event.reload.risk_level).to eq("zero")
    end

    it "makes a token for an agent nobody is there to sign in, and stops it in one click" do
      sign_in(admin)
      get "/admin/mcp/agents"
      expect(response).to have_http_status(:ok)
      post "/admin/mcp/agents", params: { name: "Nightly job" }
      token = Capybara.string(response.body).find("input[aria-label=Token]").value
      connection = AdminMcp::Connection.find_by!(name: "Nightly job")

      list = -> { post "/admin/mcp", params: { jsonrpc: "2.0", id: 1, method: "tools/list" }.to_json, headers: { "Content-Type" => "application/json", "Accept" => "application/json, text/event-stream", "Authorization" => "Bearer #{token}" } }
      list.call
      expect(response).to have_http_status(:ok)

      post "/admin/mcp/agents/#{connection.id}/disconnect"
      list.call
      expect(response).to have_http_status(:unauthorized)
    end
  end
end
