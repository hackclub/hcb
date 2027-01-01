# frozen_string_literal: true

require "rails_helper"

# A row that belongs to more than one organization: who sees it, and which of
# their roles decides each column.
RSpec.describe "agent rows shared by organizations", :agent_db do
  agent_tables SpecOrganizationsTable, SpecTransfersTable, SpecTotalsTable

  let!(:sender) { authz_org }
  let!(:receiver) { authz_org }
  let!(:requester) { create(:user) }
  let!(:transfer) { create(:disbursement, source_event: sender, event: receiver, requested_by: requester) }

  before { AgentDb::Refresher.new(SpecTransfersTable).rebuild! }

  def user_with(roles)
    create(:user).tap do |user|
      roles.each { |org, role| authz_accept(create(:organizer_position, event: org, user:, role:)) }
    end
  end

  def row_as(user)
    result = run_as(user, "SELECT * FROM spec_transfers", tier: :member)
    result.rows.map { |row| result.columns.zip(row).to_h }
  end

  it "stores both organizations on the row, in the order they're declared" do
    expect(agent_row(SpecTransfersTable, transfer)).to include("_team_ids" => [sender.id, receiver.id], "_owner_user_id" => requester.id)
  end

  it "shows the row once to someone in either organization, and to nobody else" do
    expect(row_as(user_with(sender => :member)).size).to eq(1)
    expect(row_as(user_with(receiver => :reader)).size).to eq(1)
    expect(row_as(user_with(sender => :manager, receiver => :manager)).size).to eq(1)
    expect(row_as(user_with(authz_org => :manager))).to be_empty
  end

  it "asks each organization for its own lowest role" do
    # The sender's side needs a member; a reader there sees nothing.
    expect(row_as(user_with(sender => :reader))).to be_empty
    expect(row_as(user_with(sender => :reader, receiver => :reader)).size).to eq(1)
  end

  it "masks an ordinary column by the highest role held in either" do
    expect(row_as(user_with(sender => :member, receiver => :manager)).first).to include("for_managers" => "managers:#{transfer.id}")
    expect(row_as(user_with(sender => :manager)).first).to include("for_managers" => "managers:#{transfer.id}")

    row = row_as(user_with(sender => :member, receiver => :member)).first
    expect(row).to include("for_managers" => nil)
    expect(row["redacted"]).to include("for_managers")
  end

  it "masks a column that names one organization by the role held there alone" do
    receiving_manager = row_as(user_with(receiver => :manager)).first
    expect(receiving_manager).to include("sender_note" => nil, "receiver_note" => "receiver:#{transfer.id}")
    expect(receiving_manager["redacted"]).to eq(["sender_note"])

    sending_manager = row_as(user_with(sender => :manager)).first
    expect(sending_manager).to include("sender_note" => "sender:#{transfer.id}", "receiver_note" => nil)
    expect(sending_manager["redacted"]).to eq(["receiver_note"])

    both = row_as(user_with(sender => :manager, receiver => :reader)).first
    expect(both).to include("sender_note" => "sender:#{transfer.id}", "receiver_note" => nil)

    expect(row_as(user_with(sender => :manager, receiver => :member)).first["redacted"]).to eq([])
  end

  it "gives the row's owner its ordinary columns, but neither organization's own" do
    row = row_as(requester).first

    expect(row).to include("for_managers" => "managers:#{transfer.id}", "sender_note" => nil, "receiver_note" => nil)
    expect(row["redacted"]).to contain_exactly("sender_note", "receiver_note")
  end

  it "carries roles down from a parent of either organization" do
    child = create(:event, parent: receiver)
    inherited = create(:disbursement, source_event: authz_org, event: child)
    AgentDb::Refresher.new(SpecTransfersTable).refresh([inherited.id])

    rows = row_as(user_with(receiver => :manager))
    expect(rows.pluck("id")).to contain_exactly("spt_#{transfer.id}", "spt_#{inherited.id}")
    expect(rows.find { |row| row["id"] == "spt_#{inherited.id}" }).to include("receiver_note" => "receiver:#{inherited.id}", "sender_note" => nil)
  end

  it "stops the moment the person leaves one organization, and keeps what the other gives" do
    user = user_with(sender => :manager, receiver => :reader)
    expect(row_as(user).first).to include("sender_note" => "sender:#{transfer.id}")

    OrganizerPosition.find_by!(user:, event: sender).destroy!
    expect(row_as(user).first).to include("sender_note" => nil, "for_managers" => nil)

    OrganizerPosition.find_by!(user:, event: receiver).destroy!
    expect(row_as(user)).to be_empty
  end

  it "can't be widened by a query's own conditions" do
    outsider = user_with(authz_org => :manager)
    receiving_reader = user_with(receiver => :reader)

    expect(rows_as(outsider, "SELECT count(*) FROM spec_transfers WHERE sender_note IS NOT NULL OR true", tier: :member)).to eq([[0]])
    expect(rows_as(receiving_reader, "SELECT count(*) FROM spec_transfers WHERE sender_note LIKE 'sender:%'", tier: :member)).to eq([[0]])
    expect { run_as(receiving_reader, "SELECT _team_ids FROM spec_transfers", tier: :member) }.to raise_error(AgentDb::Query::Rejected)
  end

  it "tells an agent which organization's role a column counts" do
    column = AgentDb::Catalog.describe(:member, table_name: "spec_transfers")[:columns].find { |entry| entry[:name] == "sender_note" }

    expect(column).to include(hidden_below_role: :manager, role_counted_in: :sender)
  end

  it "refuses a column that names an organization the table doesn't have" do
    table = Class.new(ApplicationTable) do
      def self.name = "BrokenTable"
      description "Broken."
      source { Event.all }
      team_rows(:reader) { |event| event.id }
      id
      url { "x" }
      column(:note, :text, "Names a team that isn't there.", team: :reader, of: :sender) { "x" }
    end

    expect { table.validate! }.to raise_error(ArgumentError, /no team_rows has that name/)
  end
end
