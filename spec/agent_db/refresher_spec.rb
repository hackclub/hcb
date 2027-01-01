# frozen_string_literal: true

require "rails_helper"

# How rows get into an agent table and stay current.
RSpec.describe AgentDb::Refresher, :agent_db do
  agent_tables SpecOrganizationsTable

  let(:table) { SpecOrganizationsTable }
  let(:refresher) { described_class.new(table) }
  let!(:org) { create(:event, name: "Before") }

  it "rebuilds every row and says when it did" do
    freeze_time do
      expect(refresher.rebuild!).to eq(Event.count)

      expect(agent_row(table, org)).to include("id" => org.public_id, "name" => "Before", "_team_ids" => [org.id], "member_count" => 0)
      expect(agent_meta(table)).to include("needs_rebuild" => false, "row_count" => Event.count, "fresh_as_of" => Time.current, "reconciled_at" => Time.current)
    end
  end

  it "drops rows whose record is gone when it rebuilds" do
    refresher.rebuild!
    org.destroy!

    refresher.rebuild!
    expect(agent_row(table, org)).to be_nil
  end

  it "refreshes the records it's given, and drops the ones that no longer exist" do
    refresher.rebuild!
    other = create(:event, name: "Other")
    org.update_columns(name: "After")

    refresher.refresh([org.id, other.id, 0])

    expect(agent_row(table, org)["name"]).to eq("After")
    expect(agent_row(table, other)["name"]).to eq("Other")

    org.destroy!
    refresher.refresh([org.id])
    expect(agent_row(table, org)).to be_nil
  end

  describe "sweeping" do
    before { travel_to(10.minutes.ago) { refresher.rebuild! } }

    it "picks up records saved since the last sweep, however they were saved" do
      Event.update_all(updated_at: 1.hour.ago)
      Event.where(id: org.id).update_all(name: "Bulk", updated_at: Time.current)
      untouched = create(:event)
      Event.where(id: untouched.id).update_all(updated_at: 1.hour.ago)

      expect(refresher.sweep!).to eq(1)
      expect(agent_row(table, org)["name"]).to eq("Bulk")
      expect(agent_meta(table)["fresh_as_of"]).to be_within(5.seconds).of(Time.current)
    end

    it "redoes a row when something it depends on changes" do
      Event.update_all(updated_at: 1.hour.ago)
      create(:organizer_position, event: org)

      expect(refresher.sweep!).to eq(1)
      expect(agent_row(table, org)["member_count"]).to eq(1)
    end

    it "misses a save that skips updated_at, until the next rebuild" do
      Event.update_all(updated_at: 1.hour.ago)
      org.update_columns(name: "Quiet")

      expect(refresher.sweep!).to eq(0)
      expect(agent_row(table, org)["name"]).to eq("Before")

      refresher.rebuild!
      expect(agent_row(table, org)["name"]).to eq("Quiet")
    end

    it "rebuilds instead when the table's class has changed" do
      allow(table).to receive(:digest).and_return("changed")
      AgentDb::Schema.sync!

      expect(agent_meta(table)["needs_rebuild"]).to be(true)
      expect(refresher.sweep!).to eq(Event.count)
      expect(agent_meta(table)["needs_rebuild"]).to be(false)
    end
  end

  it "maps a saved record to the rows that depend on it" do
    position = create(:organizer_position, event: org)

    expect(refresher.source_ids_for("OrganizerPosition", [position.id])).to eq([org.id])
    expect(refresher.source_ids_for("Event", [org.id])).to eq([org.id])
    expect(refresher.source_ids_for("User", [position.user_id])).to eq([])
  end

  it "refreshes after a save commits, once for several saves" do
    allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
    expect { 3.times { AgentDb::Watcher.changed(org) } }.to have_enqueued_job(AgentDb::RefreshJob).with("Event", [org.id], {}).once

    refresher.rebuild!
    org.update_columns(name: "Saved")
    AgentDb::RefreshJob.perform_now("Event", [org.id])
    expect(agent_row(table, org)["name"]).to eq("Saved")
  end

  describe "a record another row depends on" do
    before { refresher.rebuild! }

    it "is followed through the column it points with, when it's saved and when it's destroyed" do
      position = create(:organizer_position, event: org)
      expect { AgentDb::Watcher.changed(position) }.to have_enqueued_job(AgentDb::RefreshJob).with("OrganizerPosition", [position.id], { "spec_organizations" => [org.id] })

      AgentDb::RefreshJob.perform_now("OrganizerPosition", [position.id], { "spec_organizations" => [org.id] })
      expect(agent_row(table, org)["member_count"]).to eq(1)

      # Gone from the database, so only the record in hand knows the row.
      position.destroy!
      expect(AgentDb::Watcher.direct_source_ids("OrganizerPosition", position)).to eq("spec_organizations" => [org.id])
      AgentDb::RefreshJob.perform_now("OrganizerPosition", [position.id], { "spec_organizations" => [org.id] })
      expect(agent_row(table, org)["member_count"]).to eq(0)
    end

    it "names the row it pointed at before a change as well as the one it points at now" do
      other = create(:event)
      position = create(:organizer_position, event: org)
      position.update!(event: other)

      expect(AgentDb::Watcher.direct_source_ids("OrganizerPosition", position)).to eq("spec_organizations" => [other.id, org.id])
    end
  end

  it "reports a table's age with every answer, and refuses one that's stopped refreshing" do
    admin = create(:user, :make_admin)
    refresher.rebuild!

    expect(run_as(admin, "SELECT 1 FROM spec_organizations").freshness["spec_organizations"]).to include(stale: false, age_seconds: be < 5)

    travel_to(1.hour.from_now) do
      result = run_as(admin, "SELECT 1 FROM spec_organizations")
      expect(result.freshness["spec_organizations"]).to include(stale: true)
      expect(result.warnings.join).to include("older than it should be")
    end

    travel_to(2.days.from_now) do
      expect { run_as(admin, "SELECT 1 FROM spec_organizations") }.to raise_error(AgentDb::Query::Rejected, /can't be trusted/)
    end
  end
end
