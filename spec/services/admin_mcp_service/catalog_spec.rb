# frozen_string_literal: true

require "rails_helper"

RSpec.describe AdminMcpService::Catalog do
  before(:all) { Rails.application.eager_load! }

  let(:db_tables) { ActiveRecord::Base.connection.tables.to_set }
  let(:cataloged_tables) { described_class::TABLES_BY_NAME.keys.to_set }
  let(:forbidden_tables) { described_class::FORBIDDEN_TABLES }

  it "keeps cataloged and forbidden tables disjoint" do
    expect(cataloged_tables & forbidden_tables).to be_empty
  end

  it "only lists tables that exist in the database" do
    missing = cataloged_tables - db_tables
    expect(missing).to be_empty, "Remove missing tables from AdminMcpService::Catalog::TABLES: #{missing.to_a.sort.join(", ")}"
  end

  it "classifies every database table as either cataloged or forbidden" do
    unclassified = db_tables - cataloged_tables - forbidden_tables
    expect(unclassified).to be_empty, <<~MSG
      Classify new database tables in AdminMcpService::Catalog::TABLES or FORBIDDEN_TABLES:
        #{unclassified.to_a.sort.join("\n  ")}
    MSG
  end

  it "never exposes ApplicationPolicy secret fields, ciphertext/bidx columns, or plaintext credential columns" do
    plaintext_credential_pattern = /(?:^|_)(?:secret|password|token|code_digest|dkim_key|verification_key|private_key)(?:$|_)/i
    allowed_false_positives = Set.new(%w[
                                        events.enable_secret_santa
                                        payout_token
                                      ])

    leaks = []

    described_class::TABLES.each do |entry|
      cols = ActiveRecord::Base.connection.columns(entry.name).map(&:name)
      exposed = described_class.allowed_columns(entry.name, cols)

      exposed.each do |col|
        if col.end_with?("_ciphertext", "_bidx")
          leaks << "#{entry.name}.#{col} (encrypted/blind-index storage column)"
        end

        if described_class.secret_policy_columns.fetch(entry.name, Set.new).include?(col)
          leaks << "#{entry.name}.#{col} (declared secret in ApplicationPolicy)"
        end

        if plaintext_credential_pattern.match?(col) && !allowed_false_positives.include?("#{entry.name}.#{col}")
          leaks << "#{entry.name}.#{col} (credential-like column name)"
        end
      end
    end

    expect(leaks).to be_empty, "Restricted columns exposed by AdminMcpService::Catalog:\n  #{leaks.join("\n  ")}"
  end

  it "forbids all credential and auth tables" do
    %w[
      login_codes logins oauth_applications oauth_access_grants oauth_device_grants
      api_tokens user_sessions user_totps user_backup_codes webauthn_credentials
      user_email_updates versions console1984_commands admin_mcp_audit_logs
    ].each do |table|
      expect(described_class.allowed_table?(table)).to be(false), "Expected #{table} to be disallowed"
      expect(described_class.forbidden_table?(table)).to be(true), "Expected #{table} to be forbidden"
    end
  end
end
