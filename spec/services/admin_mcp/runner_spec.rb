# frozen_string_literal: true

require "rails_helper"

RSpec.describe AdminMcp::Runner do
  let_it_be(:admin) { create(:user, :make_admin, full_name: "Ada Admin") }
  let_it_be(:colleague) { create(:user, :make_admin, full_name: "Cole League") }
  let_it_be(:event) { create(:event, name: "Lakeside Robotics", is_public: false) }
  let_it_be(:other) { create(:event, name: "Northgate Makers", is_public: false) }
  let_it_be(:agent) { connect_agent(admin) }

  before_all do
    [admin, colleague].each { |user| create(:governance_admin_transfer_limit, user:, amount_cents: 100_000_00) }
    fund(event, 5_000_00)
  end

  before do
    user = admin
    Current.governance_request_context = Governance::RequestContext.create!(
      user:, authentication_session: create(:user_session, user:), request_id: SecureRandom.uuid, ip_address: "127.0.0.1", user_agent: "test",
      controller_name: "submissions", action_name: "approve", http_method: "POST", path: "/", occurred_at: Time.current
    )
  end

  let(:transfer_sql) { "INSERT INTO transfers (from_organization_id, to_organization_id, amount_cents, memo) VALUES (#{event.id}, #{other.id}, 100_55, 'Snacks')".sub("100_55", "10055") }

  it "runs an approved transfer once, for the exact amount, as the agent's person and approved by the approver" do
    submission = submit(agent, transfer_sql)
    expect { approve(submission, by: colleague) }.to change(Disbursement, :count).by(1)

    transfer = Disbursement.last
    expect(transfer).to have_attributes(amount: 10_055, requested_by: admin, fulfilled_by: colleague, aasm_state: "pending")
    expect(submission.reload.actions.first).to have_attributes(status: "done", approved_by: colleague, record: transfer)
    expect { approve(submission, by: colleague) }.to raise_error(AdminMcp::Error, /already finished/)
  end

  it "doesn't approve the transfer too when the approver's limit doesn't cover it" do
    small = create(:user, :make_admin)
    create(:governance_admin_transfer_limit, user: small, amount_cents: 1)
    approve(submit(agent, transfer_sql), by: small)
    expect(Disbursement.last).to be_reviewing
  end

  describe "who can approve (A3)" do
    it "is whoever could do it themselves" do
      submission = submit(agent, transfer_sql)
      expect(described_class.can_decide?(submission, colleague)).to be(true)
      expect(described_class.can_decide?(submission, create(:user, :make_auditor))).to be(false)
      expect(described_class.can_decide?(submission, create(:user))).to be(false)
      expect { approve(submission, by: create(:user)) }.to raise_error(Authz::Forbidden)
    end

    it "is only the agent's own person for hidden details, and only for that agent" do
      person = create(:user, birthday: Date.new(2009, 5, 4))
      submission = submit(agent, "INSERT INTO sensitive_access (table_name, record_id, column_name) VALUES ('users', #{person.id}, 'birthday')")
      expect(described_class.can_decide?(submission, colleague)).to be(false)

      approve(submission, by: admin)
      expect(values(agent, "SELECT birthday FROM users WHERE id = #{person.id}")).to eq(["2009-05-04"])
    end
  end

  it "won't run what the approver wasn't shown" do
    transfer = create(:disbursement, source_event: event, event: other, amount: 100, name: "Snacks")
    submission = submit(agent, "UPDATE transfers SET state = 'approved' WHERE id = #{transfer.id}")
    digest = described_class.digest(AdminMcp::Submission.find(submission.id))

    transfer.update_columns(amount: 999)
    expect { described_class.new(AdminMcp::Submission.find(submission.id)).approve!(by: colleague, digest:) }.to raise_error(described_class::Changed)
    expect(transfer.reload).to be_reviewing
  end

  it "needs its own tick for each risky action" do
    fund(event, 50_000_00)
    submission = submit(agent, transfer_sql.sub("10055", "2000000"))
    expect { approve(submission, by: colleague, confirmed: []) }.to raise_error(AdminMcp::Error, /Tick/)
    expect(submission.reload).to be_waiting
  end

  describe "when something fails (A10)" do
    it "skips what depended on it, and carries on with the rest" do
      submission = submit(agent, <<~SQL)
        INSERT INTO organizations (name) VALUES ('Lake City') RETURNING id AS city;
        UPDATE organizations SET is_frozen = false WHERE id = ref('city');
        UPDATE organizations SET risk_level = 'high' WHERE id = #{event.id};
      SQL
      allow_any_instance_of(EventService::Create).to receive(:run).and_raise("Boom")

      approve(submission, by: colleague)
      expect(submission.actions.reload.map(&:status)).to eq(%w[failed not_run done])
      expect(submission.actions.first.error).to eq("Something went wrong in HCB.")
    end

    it "undoes everything between BEGIN and COMMIT" do
      submission = submit(agent, <<~SQL)
        BEGIN;
        INSERT INTO transfers (from_organization_id, to_organization_id, amount_cents, memo) VALUES (#{event.id}, #{other.id}, 300000, 'In');
        INSERT INTO transfers (from_organization_id, to_organization_id, amount_cents, memo) VALUES (#{event.id}, #{other.id}, 300001, 'Back out');
        COMMIT;
      SQL
      expect { approve(submission, by: colleague) }.not_to change(Disbursement, :count)
      expect(submission.actions.reload.map(&:status)).to eq(%w[not_run failed])
    end

    it "commits them together, balances included" do
      submission = submit(agent, <<~SQL)
        BEGIN;
        INSERT INTO transfers (from_organization_id, to_organization_id, amount_cents, memo) VALUES (#{event.id}, #{other.id}, 300000, 'In');
        UPDATE organizations SET risk_level = 'high' WHERE id = #{other.id};
        COMMIT;
      SQL
      approve(submission, by: colleague)
      expect(submission.actions.reload.map(&:status)).to eq(%w[done done])
      expect(Event.find(other.id).balance_available_v2_cents).to eq(300_000)
    end

    it "checks the agent's settings and its person's access again" do
      submission = submit(agent, transfer_sql)
      agent.update!(action_rules: { "create_transfer" => "blocked" })
      approve(submission, by: colleague)
      expect(submission.actions.first.reload).to have_attributes(status: "failed", error: /blocked/)

      person = create(:user, :make_admin)
      submission = submit(connect_agent(person, name: "Theirs"), transfer_sql)
      person.update!(access_level: :user)
      expect { approve(submission, by: colleague) }.to raise_error(Authz::Forbidden)
    ensure
      agent.update!(action_rules: {})
    end
  end

  it "stops everything when the agent is disconnected (A14)" do
    connection = connect_agent(admin, name: "Leaving")
    token = create(:api_token, user: admin, application: connection.application, scopes: "admin_mcp")
    submission = submit(connection, transfer_sql)

    connection.disconnect!
    expect(submission.reload).to be_canceled
    expect(token.reload).to be_revoked
    expect { approve(submission, by: colleague) }.to raise_error(AdminMcp::Error, /already canceled/)
  end

  it "records what changed and puts it back, unless someone has changed it since (A13, A16)" do
    event.update!(risk_level: :slight)
    submission = submit(agent, "UPDATE organizations SET risk_level = 'high' WHERE id = #{event.id}")
    described_class.new(submission).run!
    action = submission.actions.first.reload
    expect(action).to have_attributes(status: "done", needs_approval: false, approved_by: nil, changes_made: { "risk_level" => %w[slight high] })

    AdminMcp::Action.find(action.id).undo!(by: colleague)
    expect(event.reload.risk_level).to eq("slight")

    again = submit(agent, "UPDATE organizations SET risk_level = 'moderate' WHERE id = #{event.id}")
    described_class.new(again).run!
    event.reload.update!(risk_level: :zero)
    expect { AdminMcp::Action.find(again.actions.first.id).undo!(by: colleague) }.to raise_error(AdminMcp::Error, /changed the risk level since/)
  end

  it "won't run something that needs approval without it" do
    expect { described_class.new(submit(agent, transfer_sql)).run! }.to raise_error(ArgumentError)
  end
end
