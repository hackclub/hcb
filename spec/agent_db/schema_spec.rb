# frozen_string_literal: true

require "rails_helper"

# What a tier's login role can reach, checked rather than assumed. A REVOKE
# the loader isn't allowed to make only warns, so a sync on the wrong kind of
# server would otherwise finish with nothing locked down.
RSpec.describe AgentDb::Schema, :agent_db do
  agent_tables SpecOrganizationsTable

  def as_loader(sql) = AgentDb::Connection.loader { |db| db.execute(sql) }

  # Put back whatever an example loosened, with the real methods.
  after do
    RSpec::Mocks.space.reset_all
    described_class.sync!
  end

  it "passes on a database it locked down itself" do
    expect(described_class.verify!).to be(true)
  end

  it "fails when a tier can still call a blocked function" do
    as_loader("GRANT EXECUTE ON FUNCTION pg_catalog.pg_sleep(double precision) TO PUBLIC")

    expect { described_class.verify! }.to raise_error(AgentDb::Error, /hcb_agent_admin can still reach pg_sleep\(double precision\).*once as a superuser/m)
  end

  it "fails when one tier alone can" do
    as_loader("GRANT EXECUTE ON FUNCTION pg_catalog.set_config(text, text, boolean) TO #{AgentDb::Connection.role(:member)}")

    expect { described_class.verify! }.to raise_error(AgentDb::Error, /hcb_agent_member can still reach set_config/)
  end

  it "fails when a tier can read any of Postgres's catalog" do
    as_loader("GRANT SELECT ON pg_catalog.pg_roles TO PUBLIC")
    expect { described_class.verify! }.to raise_error(AgentDb::Error, /can still reach pg_catalog\.pg_roles/)

    described_class.sync!
    as_loader("GRANT SELECT ON pg_catalog.pg_class TO #{AgentDb::Connection.role(:auditor)}")
    expect { described_class.verify! }.to raise_error(AgentDb::Error, /hcb_agent_auditor can still reach pg_catalog\.pg_class/)

    described_class.sync!
    as_loader("GRANT SELECT (table_name) ON information_schema.tables TO PUBLIC")
    expect { described_class.verify! }.to raise_error(AgentDb::Error, /can still reach information_schema\.tables/)
  end

  it "fails when a tier can call any function that isn't on the list, not only ones known to be dangerous" do
    as_loader("GRANT EXECUTE ON FUNCTION pg_catalog.pg_advisory_lock(bigint) TO PUBLIC")
    expect { described_class.verify! }.to raise_error(AgentDb::Error, /pg_advisory_lock\(bigint\)/)

    described_class.sync!
    as_loader("GRANT EXECUTE ON FUNCTION pg_catalog.pg_relation_size(regclass) TO PUBLIC")
    expect { described_class.verify! }.to raise_error(AgentDb::Error, /pg_relation_size\(regclass\)/)

    described_class.sync!
    as_loader("GRANT EXECUTE ON FUNCTION pg_catalog.current_setting(text) TO PUBLIC")
    expect { described_class.verify! }.to raise_error(AgentDb::Error, /current_setting\(text\)/)
  end

  it "grants the tiers every listed function that Postgres has, and the list names none it doesn't" do
    found = AgentDb::Connection.loader do |db|
      db.select_values("SELECT DISTINCT p.proname FROM pg_catalog.pg_proc p WHERE p.pronamespace = 'pg_catalog'::regnamespace AND has_function_privilege('#{AgentDb::Connection.role(:member)}', p.oid, 'EXECUTE')")
    end

    expect(AgentDb::Allowlist::FUNCTIONS - found).to be_empty
    expect(found).not_to include("current_setting", "set_config", "pg_sleep", "pg_relation_size", "pg_stat_get_backend_activity", "pg_stat_get_activity", "pg_total_relation_size", "pg_table_size", "pg_read_file", "query_to_xml", "regclass", "to_regclass", "version", "current_database", "inet_server_addr")
  end

  it "is run by sync, so a deploy can't skip it" do
    allow(described_class).to receive(:verify!).and_call_original

    described_class.sync!

    expect(described_class).to have_received(:verify!)
  end

  describe "when the loader isn't a superuser" do
    before { allow(described_class).to receive(:superuser?).and_return(false) }

    it "leaves the roles and Postgres's own functions alone, and still checks them" do
      allow(described_class).to receive(:lock_down_server)
      allow(described_class).to receive(:verify!).and_call_original

      expect(described_class.sync!).to be(true)

      expect(described_class).not_to have_received(:lock_down_server)
      expect(described_class).to have_received(:verify!)
    end

    it "won't pretend to lock the server down" do
      expect { described_class.lock_down! }.to raise_error(AgentDb::Error, /isn't a superuser/)
    end

    it "says what to run when the roles haven't been made" do
      allow(described_class).to receive(:missing_roles).and_return(["hcb_agent_member"])

      expect { described_class.sync! }.to raise_error(AgentDb::Error, /agent_db:lock_down/)
    end
  end

  it "fails when a tier's limits aren't the ones it should run under" do
    as_loader("ALTER ROLE #{AgentDb::Connection.role(:member)} IN DATABASE #{AgentDb::Connection.database_name} SET work_mem = '1GB'")
    AgentDb::Connection.disconnect!

    expect { described_class.verify! }.to raise_error(AgentDb::Error, /hcb_agent_member has work_mem set to 1GB, not 32MB/)
  end

  it "caps what one query may use" do
    settings = AgentDb::Connection.reader(:member) do |db|
      %w[work_mem max_parallel_workers_per_gather hash_mem_multiplier statement_timeout temp_file_limit].index_with { |name| db.select_value("SHOW #{name}") }
    end

    expect(settings).to eq("work_mem" => "32MB", "max_parallel_workers_per_gather" => "0", "hash_mem_multiplier" => "1", "statement_timeout" => "15s", "temp_file_limit" => "512MB")
  end

  it "keeps the text of a tier's queries out of what Postgres shows other sessions" do
    AgentDb::Connection.reader(:member) do |db|
      expect(db.select_value("SHOW track_activities")).to eq("off")

      db.execute("SELECT 'only the caller should see this'")
      shown = AgentDb::Connection.loader { |loader| loader.select_value("SELECT query FROM pg_catalog.pg_stat_activity WHERE pid = #{db.raw.backend_pid}") }

      expect(shown.to_s).not_to include("only the caller")
    end
  end

  it "fails when a tier's queries would be recorded" do
    as_loader("ALTER ROLE #{AgentDb::Connection.role(:admin)} IN DATABASE #{AgentDb::Connection.database_name} SET track_activities = on")
    AgentDb::Connection.disconnect!

    expect { described_class.verify! }.to raise_error(AgentDb::Error, /hcb_agent_admin has track_activities set to on, not off/)
  end
end
