# frozen_string_literal: true

require "rails_helper"

RSpec.describe AdminMcp::Reader do
  let_it_be(:admin) { create(:user, :make_admin, full_name: "Ada Admin") }
  let_it_be(:mine) { create(:event, name: "Lakeside Robotics", organizers: [admin]) }
  let_it_be(:other) { create(:event, name: "Northgate Makers") }
  let_it_be(:agent) { connect_agent(admin) }
  let_it_be(:pretending) { connect_agent(admin, name: "Pretending", pretend_is_not_admin: true) }
  let_it_be(:limited) { connect_agent(admin, name: "Limited", record_limits: { "organizations" => [other.id] }) }

  describe "what SQL it accepts" do
    [
      "DROP TABLE users",
      "UPDATE users SET access_level = 1",
      "SELECT 1; DELETE FROM users",
      "WITH gone AS (DELETE FROM public.users RETURNING *) SELECT * FROM gone",
      "SELECT * FROM public.users",
      "SELECT * FROM pg_catalog.pg_class",
      "SELECT * FROM pg_stat_activity",
      "SELECT * FROM information_schema.tables",
      "SELECT * INTO copy FROM organizations",
      "SELECT * FROM organizations FOR UPDATE",
      "SELECT pg_sleep(10)",
      "SELECT pg_read_file('/etc/passwd')",
      "SELECT set_config('transaction_read_only', 'off', true)",
      "SELECT current_setting('server_version')",
      "SELECT query_to_xml('select * from public.users', true, true, '')",
      "SELECT 'public.users'::regclass",
      "SELECT current_user",
      "SELECT version()",
      "SELECT repeat('x', 1000000000)",
      "WITH organizations AS (SELECT 1 AS id) SELECT * FROM organizations",
      "TABLE api_tokens",
      "COPY users TO '/tmp/users'",
      "EXPLAIN SELECT 1",
      "nonsense",
    ].each do |sql|
      it "refuses #{sql}" do
        expect { query(agent, sql) }.to raise_error(AdminMcp::Error)
      end
    end

    it "takes joins, CTEs, window functions and aggregates" do
      sql = <<~SQL
        WITH ranked AS (SELECT o.id, o.name, row_number() OVER (ORDER BY o.id) AS n FROM organizations o)
        SELECT count(*) FILTER (WHERE n > 0) AS total, max(name) FROM ranked
      SQL
      expect(query(agent, sql).rows.first.first).to eq(Event.count)
    end
  end

  it "runs every table, however the agent is set up" do
    [agent, pretending, limited].each do |connection|
      reader = reader(connection)
      reader.catalog.all.each_key { |name| expect { reader.query("SELECT * FROM #{name}", limit: 1) }.not_to raise_error, name }
    end
  end

  describe "credentials" do
    it "has no table or column for them" do
      expect { query(agent, "SELECT * FROM login_codes") }.to raise_error(AdminMcp::Error, /credentials/)
      expect { query(agent, "SELECT session_token FROM users") }.to raise_error(AdminMcp::Error, /credential/)
    end

    it "doesn't show anything named like one, in any table" do
      suspicious = /token|secret|password|passcode|otp|totp|cvc|backup_code|private_key|api_key|_bidx|ciphertext/
      exposed = AdminMcp::Catalog.tables.values.flat_map do |table|
        table.columns.select { |column| column.name.match?(suspicious) }.map { |column| "#{table.name}.#{column.name}" }
      end
      expect(exposed).to be_empty
    end

    it "hides anything that looks like bank details, a tax ID, a birthday or a home address, in any table" do
      personal = /account_number|routing_number|birthday|birth_date|ssn|\btin\b|tax_id|address_line|iban|bic/
      shown = AdminMcp::Catalog.tables.values.flat_map do |table|
        table.columns.select { |column| column.name.match?(personal) && !column.sensitive? }.map { |column| "#{table.name}.#{column.name}" }
      end
      expect(shown).to be_empty
    end
  end

  describe "acting as a regular user" do
    it "sees only their organizations, in any table and through any SQL" do
      fund(mine, 100)
      fund(other, 200)

      expect(values(pretending, "SELECT id FROM organizations")).to eq([mine.id])
      expect(values(pretending, "SELECT DISTINCT organization_id FROM transactions")).to eq([mine.id])
      expect { query(pretending, "SELECT * FROM review_queue") }.to raise_error(AdminMcp::Error, /staff only/)
      expect { query(pretending, "SELECT risk_level FROM organizations") }.to raise_error(AdminMcp::Error, /no column/i)
    end

    it "applies when they pretend for all of HCB, not only for the agent" do
      admin.update!(pretend_is_not_admin: true)
      expect(values(agent, "SELECT id FROM organizations")).to eq([mine.id])
    ensure
      admin.update!(pretend_is_not_admin: false)
    end

    it "still sees what anyone can: organizations with public ledgers, and nothing private about them" do
      public_org = create(:event, name: "Open Books", is_public: true, organizers: [create(:user, full_name: "Legal Name", preferred_name: "Chosen")])
      fund(public_org, 700)
      check = fund(public_org, 12)
      check.update_columns(memo: "ACCTVERIFY 0012")
      other.update!(is_public: false)

      expect(query(pretending, "SELECT name, balance_cents, team FROM public_organizations WHERE id = #{public_org.id}").rows.first.first(3)).to eq(["Open Books", 712, ["Chosen"]])
      expect(values(pretending, "SELECT amount_cents FROM public_transactions WHERE organization_id = #{public_org.id}")).to eq([700])
      expect(values(pretending, "SELECT id FROM organizations WHERE id = #{public_org.id}")).to be_empty
      expect(values(pretending, "SELECT id FROM public_organizations WHERE id = #{other.id}")).to be_empty
      expect { query(limited, "SELECT * FROM public_organizations") }.to raise_error(AdminMcp::Error)
    end

    it "can read tables whose links only staff can open" do
      expect(query(pretending, "SELECT id, name FROM users WHERE id = #{admin.id}").rows).to eq([[admin.id, "Ada Admin"]])
      expect { query(pretending, "SELECT full_name FROM users") }.to raise_error(AdminMcp::Error)
    end

    it "follows a change of role straight away" do
      person = create(:user, :make_admin)
      connection = connect_agent(person)
      expect(values(connection, "SELECT id FROM organizations")).to include(other.id)

      person.update!(access_level: :user)
      expect(values(connection, "SELECT id FROM organizations")).to be_empty
    end

    # Postgres may run the agent's conditions first, and an error in one would
    # say something about a row it can't see.
    it "doesn't run conditions on rows it can't see" do
      expect(query(pretending, "SELECT id FROM organizations WHERE 1 / (id - #{other.id}) > -5").rows.size).to eq(1)
      expect { query(agent, "SELECT id FROM organizations WHERE 1 / (id - #{other.id}) > -5") }.to raise_error(AdminMcp::Error, /division by zero/)
    end
  end

  it "keeps one person's calls and requests from another's agent, even through a condition that fails" do
    colleague = connect_agent(create(:user, :make_admin, full_name: "Cole Colleague"), name: "Colleague's")
    AdminMcp::Call.create!(connection: agent, tool: "query", goal: "Looking into Northgate", sql: "SELECT 1", mode: "admin")
    submit(agent, "INSERT INTO feedback (needed) VALUES ('Something only Ada asked for')")

    ["SELECT count(*) FROM calls WHERE goal::boolean", "SELECT count(*) FROM calls WHERE sql::int = 1", "SELECT count(*) FROM friction WHERE goal::boolean",
     "SELECT count(*) FROM requests WHERE reason::boolean", "SELECT count(*) FROM request_actions WHERE action::boolean"].each do |sql|
      expect(values(colleague, sql)).to eq([0]), sql
    end
    expect { query(agent, "SELECT count(*) FROM calls WHERE goal::boolean") }.to raise_error(AdminMcp::Error, /Looking into Northgate/)
  end

  it "keeps an agent to the records it's limited to" do
    expect(values(limited, "SELECT id FROM organizations")).to eq([other.id])
    expect(values(limited, "SELECT DISTINCT organization_id FROM memberships")).to be_empty
    expect(values(limited, "SELECT id FROM users")).to be_empty
    expect { query(limited, "SELECT * FROM app_connections") }.to raise_error(AdminMcp::Error, /limited to chosen records/)
  end

  describe "hidden details" do
    let_it_be(:person) { create(:user, full_name: "Sam Student", birthday: Date.new(2009, 5, 4)) }

    def share(connection, record_id: person.id, expires_at: 1.hour.from_now)
      submission = AdminMcp::Submission.create!(connection:, sql: "-", reason: "-", idempotency_key: SecureRandom.hex, fingerprint: "-", status: "finished")
      action = submission.actions.create!(position: 1, kind: "share_sensitive", needs_approval: true, status: "done")
      AdminMcp::Disclosure.create!(connection:, action:, table_name: "users", column_name: "birthday", record_id:, expires_at:)
    end

    it "says a value is hidden, and never lets SQL work it out" do
      result = query(agent, "SELECT id, birthday FROM users WHERE id = #{person.id}")
      expect(result.rows.first[1]).to eq("⟦hidden users.birthday ##{person.id}⟧")
      expect(result.hidden).to eq(["users", "birthday"] => [person.id])

      expect(values(agent, "SELECT id FROM users WHERE birthday::text LIKE '%2009%'")).to be_empty
      expect(values(agent, "SELECT upper(birthday) FROM users WHERE id = #{person.id}").first).not_to include("2009")
    end

    it "tells hidden from empty" do
      nobody = create(:user, birthday: nil)
      expect(values(agent, "SELECT birthday FROM users WHERE id = #{nobody.id}")).to eq([nil])
    end

    it "shows it to the agent it was shared with, for that record, until it runs out" do
      someone_else = create(:user, birthday: Date.new(2008, 1, 1))
      disclosure = share(agent)

      expect(values(agent, "SELECT birthday FROM users WHERE id = #{person.id}")).to eq(["2009-05-04"])
      expect(disclosure.reload.read_count).to eq(1)
      expect(values(agent, "SELECT birthday FROM users WHERE id = #{someone_else.id}").first).to include("hidden")
      expect(values(connect_agent(admin, name: "Another"), "SELECT birthday FROM users WHERE id = #{person.id}").first).to include("hidden")

      disclosure.update!(expires_at: 1.minute.ago)
      expect(values(agent, "SELECT birthday FROM users WHERE id = #{person.id}").first).to include("hidden")
    end

    it "doesn't fill in a marker someone typed" do
      note = create(:comment, commentable: other, user: admin, content: "Staff think this is fraud", admin_only: true)
      forged = "⟦text comments.content ##{note.id}⟧ ⟦hidden users.birthday ##{person.id}⟧"

      expect(values(pretending, "SELECT '#{forged}'")).to eq([forged])
      expect(values(agent, "SELECT '⟦hidden users.birthday ##{person.id}⟧'").first).to include("hidden")
      expect(values(agent, "SELECT '⟦text users.birthday ##{person.id}⟧'").first).not_to include("2009")
    end
  end

  it "reads encrypted comments, without letting regular users see staff-only ones" do
    create(:comment, commentable: mine, user: admin, content: "For the team", admin_only: false)
    create(:comment, commentable: mine, user: admin, content: "For staff", admin_only: true)

    expect(values(agent, "SELECT content FROM comments")).to contain_exactly("For the team", "For staff")
    expect(values(pretending, "SELECT content FROM comments")).not_to include("For staff")
  end

  it "agrees with HCB on balances, which leave out items with no transaction behind them" do
    fund(other, 12_345)
    unpaid = create(:ledger_item, amount_cents: 99_999, memo: "Unpaid invoice")
    Ledger::Mapping.map_primary!(ledger: other.ledger, ledger_item: unpaid, mapped_by: Ledger::Mapper::SYSTEM)
    unpaid.update_columns(amount_cents: 99_999, status: "intended")

    expected = other.ledger.balance_cents
    expect(expected).to eq(12_345)
    expect(values(agent, "SELECT balance_cents FROM organizations WHERE id = #{other.id}")).to eq([expected])
    expect(values(agent, "SELECT sum(amount_cents) FROM transactions WHERE organization_id = #{other.id}")).to eq([expected])
  end

  it "takes off fees HCB hasn't charged yet, as HCB does when it checks someone can pay" do
    sender = create(:event, plan_type: Event::Plan::Standard)
    settle = ->(cents) { create(:canonical_event_mapping, canonical_transaction: create(:canonical_transaction, amount_cents: cents), event: sender) }
    pending = lambda do |cents, **columns|
      item = fund(sender, cents)
      create(:canonical_pending_transaction, amount_cents: cents, fronted: cents.positive?).update_columns(ledger_item_id: item.id, **columns)
      item.update_columns(amount_cents: cents, ct_count: 0, cpt_count: 1, status: "pending")
    end
    balances = -> { query(agent, "SELECT balance_cents, uncharged_fees_cents FROM organizations WHERE id = #{sender.id}").rows.first.first(2) }
    expected = -> { Event.find(sender.id).then { |event| [event.balance_available_v2_cents, [event.ledger.fronted_fee_balance_cents, 0].max] } }

    settle.call(100_005)
    expect(balances.call).to eq(expected.call).and eq([93_004, 7_001])

    pending.call(10_000)
    expect(balances.call).to eq(expected.call).and eq([102_304, 7_701])

    paid = settle.call(-3_000)
    Fee.find_or_initialize_by(canonical_event_mapping: paid).update!(event: sender, reason: "HACK CLUB FEE", amount_cents_as_decimal: 0, event_sponsorship_fee: 0.07)
    pending.call(-1_000, raw_pending_bank_fee_transaction_id: 1)
    expect(balances.call).to eq(expected.call).and eq([102_304, 3_701])

    transfer = create(:disbursement, source_event: sender, event: other, amount: 104_000, requested_by: admin, aasm_state: :reviewing)
    Ledger::Item.where(linked_object_type: "Disbursement::Outgoing", linked_object_id: transfer.id).delete_all
    expect(values(agent, "SELECT worth_checking FROM transfer_reviews WHERE id = #{transfer.id}").first).to include("The sender can't cover it")

    # A credit isn't theirs to spend.
    sender.fees.update_all(amount_cents_as_decimal: -5_000)
    expect(balances.call).to eq(expected.call).and eq([106_005, 0])
  end

  it "says what a sender had before a transfer and would have after, whether or not HCB took it off already" do
    fund(mine, 10_000)
    transfer = create(:disbursement, source_event: mine, event: other, amount: 7_000, requested_by: admin, aasm_state: :reviewing)
    columns = "from_balance_cents, from_balance_before_cents, from_balance_after_cents, worth_checking"
    row = -> { query(agent, "SELECT #{columns} FROM transfer_reviews WHERE id = #{transfer.id}").rows.first }

    Ledger::Item.where(linked_object_type: "Disbursement::Outgoing", linked_object_id: transfer.id).delete_all
    expect(row.call.first(3)).to eq([10_000, 10_000, 3_000])

    taken = fund(mine, -7_000)
    taken.update_columns(linked_object_type: "Disbursement::Outgoing", linked_object_id: transfer.id, status: "pending")
    expect(row.call.first(3)).to eq([3_000, 10_000, 3_000])
    expect(row.call[3]).to include("More than half of what the sender had")

    transfer.update_columns(amount: 12_000)
    taken.update_columns(amount_cents: -12_000)
    expect(row.call[3]).to include("The sender can't cover it")
  end

  describe "answers people can check" do
    it "adds a link to each record, and not to totals" do
      item = fund(mine, 500)
      result = query(agent, "SELECT memo FROM transactions WHERE id = #{item.id}")
      expect(result.columns).to eq(%w[memo url])
      expect(result.rows.first.last).to end_with("/transactions/#{item.hashid}")
      expect(query(agent, "SELECT count(*) FROM transactions").columns).to eq(["count"])
    end

    it "says when it cut the answer short" do
      expect(query(agent, "SELECT id FROM organizations", limit: 1).truncated).to be(true)
      expect(query(agent, "SELECT id FROM organizations", limit: 1000).truncated).to be(false)
    end

    it "says which columns people typed, through aliases" do
      expect(query(agent, "SELECT o.id, o.title FROM (SELECT id, name AS title FROM organizations) o").user_written).to eq(["title"])
    end
  end

  it "builds its tables once, even when the first requests arrive together" do
    whole = AdminMcp::Catalog.tables
    AdminMcp::Catalog.instance_variable_set(:@tables, nil)
    built = Array.new(4) { Thread.new { AdminMcp::Catalog.tables } }.map(&:value)
    expect(built.uniq(&:object_id).size).to eq(1)
    expect(built.first.keys).to eq(whole.keys)
  end

  it "doesn't say whether a record exists to an agent that can't see it" do
    hidden = create(:event, name: "Quiet Club", is_public: false)
    missing = /couldn't find a record/

    ["https://hcb.hackclub.com/#{hidden.slug}", hidden.public_id, "https://hcb.hackclub.com/no-such-organization"].each do |text|
      expect { query(pretending, "SELECT hcb_id('#{text}')") }.to raise_error(AdminMcp::Error, missing), text
      expect { query(limited, "SELECT hcb_id('#{text}')") }.to raise_error(AdminMcp::Error, missing), text
    end
    expect(values(agent, "SELECT hcb_id('https://hcb.hackclub.com/#{hidden.slug}')")).to eq([hidden.id])
    expect(values(pretending, "SELECT hcb_id('#{mine.public_id}')")).to eq([mine.id])
    expect(values(limited, "SELECT hcb_id('#{other.public_id}')")).to eq([other.id])
    expect(AdminMcp::PublicId::TABLES.values.flatten - AdminMcp::Catalog.tables.keys).to be_empty
  end

  it "turns links and public IDs into ids" do
    expect(values(agent, "SELECT name FROM organizations WHERE id = hcb_id('#{mine.public_id}')")).to eq(["Lakeside Robotics"])
    expect(values(agent, "SELECT name FROM organizations WHERE id = hcb_id('https://hcb.hackclub.com/#{mine.slug}')")).to eq(["Lakeside Robotics"])
  end
end
