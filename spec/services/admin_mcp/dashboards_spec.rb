# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Agent dashboards" do
  let_it_be(:admin) { create(:user, :make_admin, full_name: "Ada Admin") }
  let_it_be(:colleague) { create(:user, :make_admin) }
  let_it_be(:mine) { create(:event, name: "Lakeside Robotics", is_public: false, organizers: [admin]) }
  let_it_be(:other) { create(:event, name: "Northgate Makers", is_public: false) }
  let_it_be(:agent) { connect_agent(admin) }

  before_all { fund(mine, 5_000_00) }

  # Submits and runs, like the tool does.
  def run(sql, connection: agent)
    submission = submit(connection, sql)
    AdminMcp::Runner.new(submission).run! if submission.waiting? && submission.actions.none?(&:needs_approval?)
    submission.reload
  end

  def panel(sql, shows: "table", connection: agent, title: "Panel")
    submission = run("INSERT INTO dashboards (name) VALUES ('Board') RETURNING id AS board; INSERT INTO dashboard_panels (dashboard_id, title, shows, sql) VALUES (ref('board'), '#{title}', '#{shows}', $$#{sql}$$)", connection:)
    AdminMcp::DashboardPanel.find(submission.actions.last.result["id"])
  end

  it "makes a whole dashboard in one go, without waiting for anyone" do
    submission = run(<<~SQL)
      INSERT INTO dashboards (name, description) VALUES ('Money', 'What came in') RETURNING id AS board;
      INSERT INTO dashboard_panels (dashboard_id, title, shows, sql) VALUES
        (ref('board'), 'Organizations', 'number', $$SELECT count(*) AS organizations FROM organizations$$),
        (ref('board'), 'By organization', 'bar', $$SELECT name, balance_cents FROM organizations ORDER BY 2 DESC LIMIT 5$$);
    SQL

    expect(submission).to be_finished
    expect(submission.actions).to all(be_done)
    dashboard = AdminMcp::Dashboard.last
    expect(dashboard).to have_attributes(user: admin, name: "Money")
    expect(dashboard.panels.map(&:title)).to eq(["Organizations", "By organization"])
    expect(submission.actions.last.result["url"]).to eq(dashboard.url)
    expect(query(agent, "SELECT panel_count, url FROM dashboards WHERE id = #{dashboard.id}").rows).to eq([[2, dashboard.url]])
  end

  it "shows what's true now, not when it was made" do
    panel = panel("SELECT balance_cents FROM organizations WHERE id = #{mine.id}", shows: "number")
    expect(panel.data.rows).to eq([[5_000_00]])

    fund(mine, 1_00)
    expect(AdminMcp::DashboardPanel.find(panel.id).data.rows).to eq([[5_001_00]])
  end

  it "waits for a person if the agent's person asked for that" do
    strict = connect_agent(admin, name: "Strict", action_rules: { "create_dashboard" => "approval" })
    submission = submit(strict, "INSERT INTO dashboards (name) VALUES ('Board')")
    expect(submission.actions.first).to be_needs_approval
    expect(AdminMcp::Runner.can_decide?(submission, admin)).to be(true)
    expect(AdminMcp::Runner.can_decide?(submission, colleague)).to be(false)
  end

  it "still asks a person about other steps that build on an earlier one" do
    submission = submit(agent, "INSERT INTO organizations (name) VALUES ('New') RETURNING id AS org; UPDATE organizations SET risk_level = 'high' WHERE id = ref('org')")
    expect(submission.actions).to all(be_needs_approval)
  end

  describe "who sees what" do
    it "never shows a hidden value, even while the agent may read it" do
      sam = create(:user, birthday: Date.new(2008, 3, 9))
      submission = submit(agent, "INSERT INTO sensitive_access (table_name, record_id, column_name) VALUES ('users', #{sam.id}, 'birthday')")
      approve(submission, by: admin)
      sql = "SELECT birthday FROM users WHERE id = #{sam.id}"
      expect(values(agent, sql).first).to include("2008")

      shown = panel(sql).data.rows.first.first
      expect(shown).to match(AdminMcp::Cells::MARKER)
      expect(shown).not_to include("2008")
    end

    it "keeps to the limits of the agent that wrote the query" do
      limited = connect_agent(admin, name: "Limited", record_limits: { "organizations" => [mine.id] })
      count = panel("SELECT count(*) FROM organizations", shows: "number", connection: limited)
      expect(count.data.rows).to eq([[1]])
      expect(count.data).to be_filtered

      run("UPDATE dashboard_panels SET sql = 'SELECT count(*) FROM organizations WHERE id > 0' WHERE id = #{count.id}")
      expect(count.reload.data.rows).to eq([[Event.count]])
    end

    it "follows the person's role as it is now" do
      person = create(:user, :make_admin)
      panel = panel("SELECT count(*) FROM organizations", shows: "number", connection: connect_agent(person))
      expect(panel.data.rows).to eq([[Event.count]])

      person.update!(access_level: :user)
      expect(AdminMcp::DashboardPanel.find(panel.id).data.rows).to eq([[0]])
    end

    it "is only for the person it was made for" do
      board = panel("SELECT 1").dashboard
      theirs = connect_agent(colleague)
      expect(values(theirs, "SELECT id FROM dashboards WHERE id = #{board.id}")).to be_empty
      expect(values(theirs, "SELECT id FROM dashboard_panels WHERE dashboard_id = #{board.id}")).to be_empty
      expect { submit(theirs, "INSERT INTO dashboard_panels (dashboard_id, title, shows, sql) VALUES (#{board.id}, 'x', 'table', 'SELECT 1')") }.to raise_error(AdminMcp::Error, /no dashboard/)
    end
  end

  describe "panels that can't work are refused when they're made" do
    {
      "a query that fails"           => ["table", "SELECT nope FROM organizations", /no column/],
      "a credential"                 => ["table", "SELECT * FROM api_tokens", /credentials/],
      "a write"                      => ["table", "DELETE FROM organizations WHERE id = 1", /one SELECT/],
      "two queries"                  => ["table", "SELECT 1; SELECT 2", /one SELECT/],
      "a number with many rows"      => ["number", "SELECT * FROM generate_series(1, 5)", /one row/],
      "a chart of text"              => ["bar", "SELECT name, slug FROM organizations", /isn't a number/],
      "a chart with nothing to plot" => ["bar", "SELECT name FROM organizations", /then 1 to 3 number columns/],
      "money next to counts"         => ["bar", "SELECT name, balance_cents, member_count FROM organizations", /different scales/],
      "a line that isn't over time"  => ["line", "SELECT name, balance_cents FROM organizations", /date or time/],
      "a kind that doesn't exist"    => ["pie", "SELECT 1", /shows must be one of/],
    }.each do |what, (shows, sql, message)|
      it(what) { expect { panel(sql, shows:) }.to raise_error(AdminMcp::Error, message) }
    end

    it "tells the agent when a panel is empty" do
      submission = run("INSERT INTO dashboards (name) VALUES ('B') RETURNING id AS b; INSERT INTO dashboard_panels (dashboard_id, title, shows, sql) VALUES (ref('b'), 'None', 'table', 'SELECT id FROM organizations WHERE id = 0')")
      expect(submission.actions.last.result["note"]).to include("no rows")
    end

    it "stops at #{AdminMcp::Dashboard::MAX_PANELS} panels" do
      board = panel("SELECT 1").dashboard
      (AdminMcp::Dashboard::MAX_PANELS - 1).times { |n| board.panels.create!(connection: agent, position: n, title: "x", shows: "table", sql: "SELECT 1") }
      expect { submit(agent, "INSERT INTO dashboard_panels (dashboard_id, title, shows, sql) VALUES (#{board.id}, 'x', 'table', 'SELECT 1')") }.to raise_error(AdminMcp::Error, /holds 12/)
    end
  end

  describe "changing and undoing" do
    it "puts back what was there, unless it's been changed since" do
      panel = panel("SELECT 1 AS one", title: "First")
      first = run("UPDATE dashboard_panels SET title = 'Second', shows = 'number' WHERE id = #{panel.id}").actions.first
      expect(panel.reload).to have_attributes(title: "Second", shows: "number")
      first.undo!(by: admin)
      expect(panel.reload).to have_attributes(title: "First", shows: "table")

      second = run("UPDATE dashboard_panels SET title = 'Third' WHERE id = #{panel.id}").actions.first
      run("UPDATE dashboard_panels SET title = 'Fourth' WHERE id = #{panel.id}")
      expect { second.undo!(by: admin) }.to raise_error(AdminMcp::Error, /changed again/)
    end

    it "brings back a deleted panel or dashboard" do
      panel = panel("SELECT 1")
      board = panel.dashboard
      removed = run("DELETE FROM dashboard_panels WHERE id = #{panel.id}").actions.first
      expect(board.panels.reload).to be_empty
      removed.undo!(by: admin)
      expect(board.panels.reload).to eq([panel])

      deleted = run("DELETE FROM dashboards WHERE id = #{board.id}").actions.first
      expect(AdminMcp::Dashboard.find_by(id: board.id)).to be_nil
      deleted.undo!(by: admin)
      expect(AdminMcp::Dashboard.find(board.id).panels).to eq([panel])
    end

    it "takes away what it added" do
      submission = run("INSERT INTO dashboards (name) VALUES ('Oops')")
      submission.actions.first.undo!(by: admin)
      expect(AdminMcp::Dashboard.find_by(name: "Oops")).to be_nil
    end
  end

  it "stays when the agent is disconnected" do
    leaving = connect_agent(admin, name: "Leaving")
    panel = panel("SELECT 1 AS one", connection: leaving)
    leaving.disconnect!
    expect(AdminMcp::DashboardPanel.find(panel.id).data.rows).to eq([[1]])
  end
end
