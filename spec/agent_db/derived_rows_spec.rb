# frozen_string_literal: true

require "rails_helper"

# Rows whose figures come from other tables' rows: an organization's total
# from its transfers. They have to follow a row that moves away, and be
# checked against the rows they're summed from.
RSpec.describe "agent rows derived from other tables", :agent_db do
  agent_tables SpecOrganizationsTable, SpecTransfersTable, SpecTotalsTable

  let!(:first) { create(:event) }
  let!(:second) { create(:event) }
  let!(:transfer) { create(:disbursement, event: first, amount: 500) }
  let(:transfers) { AgentDb::Refresher.new(SpecTransfersTable) }
  let(:totals) { AgentDb::Refresher.new(SpecTotalsTable) }

  def received(org) = agent_row(SpecTotalsTable, org)["received_cents"]

  before do
    travel_to(10.minutes.ago) { [transfers, totals].each(&:rebuild!) }
    Event.update_all(updated_at: 1.hour.ago)
    Disbursement.update_all(updated_at: 1.hour.ago)
  end

  it "starts out agreeing" do
    expect([received(first), received(second)]).to eq([500, 0])
  end

  describe "when a row moves from one organization to another" do
    # However it was moved: nothing here runs a callback on either organization.
    before { Disbursement.where(id: transfer.id).update_all(event_id: second.id, updated_at: Time.current) }

    it "redoes the organization it left and the one it joined on a refresh" do
      transfers.refresh([transfer.id])

      expect([received(first), received(second)]).to eq([0, 500])
    end

    it "does the same on a sweep" do
      expect(transfers.sweep!).to eq(1)

      expect([received(first), received(second)]).to eq([0, 500])
    end

    it "leaves both alone when asked not to cascade" do
      transfers.refresh([transfer.id], cascade: false)

      expect([received(first), received(second)]).to eq([500, 0])
    end
  end

  it "redoes the organization a row pointed at when the row's record is deleted" do
    Disbursement.where(id: transfer.id).delete_all
    transfers.refresh([transfer.id])

    expect(agent_row(SpecTransfersTable, transfer)).to be_nil
    expect(received(first)).to eq(0)
  end

  it "redoes the organization a new row points at" do
    added = create(:disbursement, event: second, amount: 70)
    transfers.refresh([added.id])

    expect(received(second)).to eq(70)
  end

  describe "the check after a sweep" do
    it "redoes rows that disagree with the rows they're summed from" do
      # A change nothing notices: no callback, no timestamp, no cascade.
      transfer.update_columns(amount: 900)
      transfers.refresh([transfer.id], cascade: false)
      expect(received(first)).to eq(500)

      expect(totals.reconcile!).to eq(1)

      expect(received(first)).to eq(900)
      expect(agent_meta(SpecTotalsTable)["unreconciled_rows"]).to eq(0)
    end

    it "does nothing when everything agrees" do
      expect(totals.reconcile!).to eq(0)
      expect(transfers.reconcile!).to be_nil
    end

    it "runs from the sweep job, after every table has been swept" do
      transfer.update_columns(amount: 900)
      Disbursement.where(id: transfer.id).update_all(updated_at: Time.current)
      # spec_totals is swept before spec_transfers and has no reason to redo this row.
      AgentDb::SweepJob.perform_now

      expect(received(first)).to eq(900)
    end

    it "waits while a table it reads is still being rebuilt" do
      AgentDb::Connection.loader { |db| db.execute("UPDATE meta.tables SET needs_rebuild = true WHERE name = 'spec_transfers'") }

      expect(totals.reconcile!).to be_nil
    end

    it "says so, on the table and on answers that use it, when redoing a row doesn't settle it" do
      # The two tables are made to disagree in a way HCB's records don't explain.
      AgentDb::Connection.loader { |db| db.execute("UPDATE data.spec_transfers SET amount_cents = 1") }
      allow(Rails.error).to receive(:report)

      expect(totals.reconcile!).to eq(1)

      expect(agent_meta(SpecTotalsTable)["unreconciled_rows"]).to eq(1)
      expect(Rails.error).to have_received(:report).with(an_object_having_attributes(message: /spec_totals: 1 rows still fail the check that received_cents equals/), handled: true)

      result = run_as(create(:user, :make_admin), "SELECT unreconciled_rows FROM table_freshness WHERE table_name = 'spec_totals'")
      expect(result.rows).to eq([[1]])
      expect(run_as(create(:user, :make_admin), "SELECT 1 FROM spec_totals").warnings.join).to include("1 rows of spec_totals disagree")
    end
  end
end
