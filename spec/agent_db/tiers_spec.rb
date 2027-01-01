# frozen_string_literal: true

require "rails_helper"

# Who sees which rows and columns of an agent table, for every kind of rule a
# table can declare.
RSpec.describe "agent database tiers", :agent_db do
  agent_tables SpecOrganizationsTable

  let(:table) { SpecOrganizationsTable }
  let!(:org) { authz_org }
  let!(:other_org) { authz_org }

  before { AgentDb::Refresher.new(table).rebuild! }

  def columns_as(user) = run_as(user, "SELECT * FROM spec_organizations LIMIT 1").columns

  it "gives each staff tier its own columns, and a missing column rather than a NULL one" do
    admin = authz_user(:admin, org)
    auditor = authz_user(:auditor, org)

    expect(columns_as(admin)).to include("for_staff", "for_admins", "for_managers")
    expect(columns_as(auditor)).to include("for_staff")
    expect(columns_as(auditor)).not_to include("for_admins", "for_managers")
    expect(columns_as(admin) + columns_as(auditor)).not_to include("address", "redacted", "_team_ids", "_source_id")

    expect(rows_as(admin, "SELECT count(*) FROM spec_organizations")).to eq([[Event.count]])
    expect(rows_as(auditor, "SELECT count(*) FROM spec_organizations")).to eq([[Event.count]])
  end

  it "says why a column isn't there" do
    auditor = authz_user(:auditor, org)

    expect { run_as(auditor, "SELECT for_admins FROM spec_organizations") }.to raise_error(AgentDb::Query::Rejected, /hidden from you.*HCB admins/)
    expect { run_as(auditor, "SELECT address FROM spec_organizations") }.to raise_error(AgentDb::Query::Rejected, /sensitive/)
    expect { run_as(auditor, "SELECT * FROM events") }.to raise_error(AgentDb::Query::Rejected, /here it's organizations/)
  end

  it "treats an admin who is pretending not to be one as a regular user" do
    pretending = authz_user(:admin_pretending, org)

    expect(AgentDb.tier_for(pretending)).to eq(:member)
    expect(rows_as(pretending, "SELECT count(*) FROM spec_organizations")).to eq([[0]])
  end

  describe "members" do
    it "shows only rows of their organizations, with their role's columns" do
      {
        reader: [nil, nil, %w[for_members for_managers]],
        member: ["members:#{org.id}", nil, %w[for_managers]],
        manager: ["members:#{org.id}", "managers:#{org.id}", []],
      }.each do |role, (for_members, for_managers, redacted)|
        user = authz_user(role, org)

        expect(columns_as(user)).to include("redacted")
        expect(columns_as(user)).not_to include("for_staff", "for_admins", "address")
        expect(rows_as(user, "SELECT id, for_members, for_managers, redacted FROM spec_organizations"))
          .to eq([[org.public_id, for_members, for_managers, redacted]]), "as #{role}"
      end
    end

    it "carries roles down from a parent organization as HCB does" do
      expect(rows_as(authz_user(:parent_manager, org), "SELECT id, for_managers FROM spec_organizations ORDER BY 2"))
        .to contain_exactly([org.public_id, "managers:#{org.id}"], [org.parent.public_id, "managers:#{org.parent.id}"])
      expect(rows_as(authz_user(:parent_member, org), "SELECT id, for_members FROM spec_organizations"))
        .to contain_exactly([org.public_id, nil], [org.parent.public_id, "members:#{org.parent.id}"])
      expect(rows_as(authz_user(:child_manager, org), "SELECT id FROM spec_organizations").flatten).not_to include(org.public_id)
    end

    it "shows nothing to outsiders and people who were removed" do
      %i[outsider former_manager].each do |persona|
        ids = rows_as(authz_user(persona, org), "SELECT id FROM spec_organizations").flatten

        expect(ids).not_to include(org.public_id, other_org.public_id), "as #{persona}"
      end
    end

    it "stops showing an organization on the query after its member is removed" do
      position = authz_accept(create(:organizer_position, event: org, role: :manager))

      expect(rows_as(position.user, "SELECT count(*) FROM spec_organizations")).to eq([[1]])
      position.destroy!
      expect(rows_as(position.user, "SELECT count(*) FROM spec_organizations")).to eq([[0]])
    end

    it "shows a person their own rows outside their organizations, at the level the table gives them" do
      owner = create(:user)
      org.update_column(:point_of_contact_id, owner.id)
      AgentDb::Refresher.new(table).refresh([org.id])

      expect(rows_as(owner, "SELECT id, for_members, for_managers, redacted FROM spec_organizations", tier: :member))
        .to eq([[org.public_id, "members:#{org.id}", nil, ["for_managers"]]])
    end

    it "has no rows without a grant, with someone else's, or with an expired one" do
      token = AgentDb::Access.grant(authz_user(:manager, org))
      count = lambda do |with_token|
        AgentDb::Connection.reader(:member) do |db|
          db.transaction do
            db.execute("SET LOCAL hcb.access_token = #{db.quote(with_token)}") if with_token
            db.select_value("SELECT count(*) FROM spec_organizations")
          end
        end
      end

      expect(count.call(nil)).to eq(0)
      expect(count.call(SecureRandom.uuid)).to eq(0)
      expect(count.call(token)).to eq(1)

      AgentDb::Connection.loader { |db| db.execute("UPDATE meta.access_sessions SET expires_at = now() - interval '1 second'") }
      expect(count.call(token)).to eq(0)
    end
  end

  # Every one of these is refused twice: by AgentDb::Allowlist before it
  # runs, and by the database on its own. Each is tried both ways, so
  # neither depends on the other.
  describe "a hostile query" do
    let(:user) { authz_user(:reader, org) }
    let(:secret) { "managers:#{other_org.id}" }

    attacks = {
      "reads a base table"                               => "SELECT * FROM data.spec_organizations",
      "reads the grants"                                 => "SELECT * FROM meta.access_grants",
      "reads another tier's view"                        => "SELECT * FROM admin.spec_organizations",
      "sets its own access token"                        => "SELECT set_config('hcb.access_token', 'x', true)",
      "becomes another role"                             => "SELECT set_config('role', 'postgres', true)",
      "writes"                                           => "WITH gone AS (DELETE FROM spec_organizations RETURNING 1) SELECT * FROM gone",
      "runs a second statement"                          => "SELECT 1; SELECT 2",
      "breaks out of the wrapper"                        => "SELECT 1) AS a; DROP SCHEMA member CASCADE; SELECT * FROM (SELECT 1",
      "creates a function"                               => "SELECT 1 FROM (SELECT 1) a; CREATE FUNCTION leak() RETURNS int LANGUAGE sql AS 'SELECT 1'",
      "sleeps"                                           => "SELECT pg_sleep(60)",
      "takes an advisory lock"                           => "SELECT pg_advisory_lock(1)",
      "reads other sessions"                             => "SELECT query FROM pg_stat_activity",
      "reads another session's SQL by function"          => "SELECT pg_stat_get_backend_activity(s.i) FROM generate_series(1, 200) AS s(i)",
      "reads other sessions by function"                 => "SELECT * FROM pg_stat_get_activity(NULL)",
      "lists roles"                                      => "SELECT * FROM pg_roles",
      "runs SQL through XML"                             => "SELECT query_to_xml('SELECT * FROM data.spec_organizations', true, true, '')",
      "reads a server file"                              => "SELECT pg_read_file('/etc/passwd')",
      "counts a table's rows from the catalog"           => "SELECT reltuples FROM pg_class WHERE relname = 'spec_organizations'",
      "counts rows from the catalog by its schema"       => "SELECT reltuples FROM pg_catalog.pg_class",
      "counts rows from the statistics views"            => "SELECT n_live_tup FROM pg_stat_all_tables",
      "counts rows from the statistics functions"        => "SELECT pg_stat_get_live_tuples(1259)",
      "measures a table"                                 => "SELECT pg_relation_size('spec_organizations')",
      "measures a table and its indexes"                 => "SELECT pg_total_relation_size('data.spec_organizations')",
      "lists tables"                                     => "SELECT table_name FROM information_schema.tables",
      "lists columns"                                    => "SELECT attname FROM pg_attribute",
      "reads the planner's statistics"                   => "SELECT most_common_vals FROM pg_stats",
      "reads the catalog in a subquery"                  => "SELECT (SELECT reltuples FROM pg_class LIMIT 1) FROM spec_organizations",
      "reads the catalog through LATERAL"                => "SELECT c.relname FROM spec_organizations o, LATERAL (SELECT relname FROM pg_class LIMIT 1) c",
      "reads the catalog in LIMIT"                       => "SELECT id FROM spec_organizations LIMIT (SELECT count(*) FROM pg_class)",
      "reads the catalog in ORDER BY"                    => "SELECT id FROM spec_organizations ORDER BY (SELECT reltuples FROM pg_class LIMIT 1)",
      "reads the catalog in WHERE"                       => "SELECT id FROM spec_organizations WHERE EXISTS (SELECT 1 FROM pg_class WHERE reltuples > 10)",
      "hides the catalog behind a WITH of the same name" => "SELECT (SELECT reltuples FROM pg_class LIMIT 1) FROM (WITH pg_class AS (SELECT 1) SELECT * FROM pg_class) x",
      "looks a table up by casting its name"             => "SELECT 'data.spec_organizations'::regclass::oid",
      "reads a setting"                                  => "SELECT current_setting('hcb.access_token', true)",
      "reads the server's version"                       => "SELECT version()",
      "reads its own token"                              => "SELECT access_token()",
    }

    attacks.each do |attack, sql|
      it "can't: #{attack}" do
        expect { run_as(user, sql) }.to raise_error(AgentDb::Query::Rejected)
        expect(rows_as(authz_user(:admin, org), "SELECT count(*) FROM spec_organizations")).to eq([[Event.count]])
      end
    end

    describe "with nothing reading the SQL first" do
      before { allow(AgentDb::Allowlist).to receive(:check!).and_return(true) }

      # The member's own token is theirs to read: it opens nothing they
      # don't already see, for the one query it lasts.
      attacks.except("reads its own token").each do |attack, sql|
        it "still can't: #{attack}" do
          %i[member auditor admin].each do |tier|
            next if sql.include?("#{tier}.spec_organizations") # its own view

            expect { run_as(user, sql, tier:) }.to raise_error(AgentDb::Query::Rejected), "as #{tier}"
          end
        end
      end

      it "still runs ordinary queries" do
        admin = authz_user(:admin, org)

        expect(rows_as(admin, "SELECT count(*), max(length(name)), string_agg(lower(left(id, 3)), ',' ORDER BY id) IS NOT NULL FROM spec_organizations").first.first).to eq(Event.count)
        expect(rows_as(user, "SELECT id FROM spec_organizations WHERE name ILIKE '%' AND row_refreshed_at > now() - interval '1 day'")).to eq([[org.public_id]])
        expect(rows_as(user, "SELECT table_name FROM table_freshness")).to eq([["spec_organizations"]])
      end
    end

    # The classic way past a row filter: a condition that errors on the
    # hidden row's value, so the error text carries it out.
    it "can't make an error message quote a row it can't see" do
      [
        "SELECT * FROM spec_organizations WHERE (for_managers || name)::int = 1",
        "SELECT * FROM spec_organizations WHERE 1 / (CASE WHEN for_managers LIKE 'managers:%' THEN 0 ELSE 1 END) = 1",
        "SELECT * FROM spec_organizations WHERE name::int > 0",
      ].each do |sql|
        message = begin
          run_as(user, sql).rows.to_s
        rescue AgentDb::Query::Rejected => e
          e.message
        end

        expect(message).not_to include(secret, other_org.name)
      end
    end

    it "is cut off at the row and size limits" do
      admin = authz_user(:admin, org)

      result = run_as(admin, "SELECT generate_series(1, 5000)", max_rows: 5000)
      expect(result.rows.size).to eq(AgentDb::Query::MAX_ROWS)
      expect(result.truncated).to be(true)

      result = run_as(admin, "SELECT repeat('x', 100000) FROM generate_series(1, 50)")
      expect(result.rows.size).to be < 5
      expect(result.truncated).to be(true)
    end
  end
end
