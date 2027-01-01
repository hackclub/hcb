# frozen_string_literal: true

require "rails_helper"

# Every table in app/agent_tables: it's well formed, it renders, and what it
# shows each role matches the policy it names.
RSpec.describe "agent tables", :agent_db do
  let(:tables) { AgentDb::Registry.tables }

  it "are all valid" do
    expect { AgentDb::Registry.validate! }.not_to raise_error
    expect(tables.map(&:table_name)).to include("organizations", "transactions", "card_grants")
  end

  it "all rebuild, and every tier can read every table it's shown" do
    org = authz_org(:with_positive_balance)
    create(:card_grant, event: org)
    create(:ledger_item)

    tables.each { |table| expect(AgentDb::Refresher.new(table).rebuild!).to be >= 0 }

    { admin: authz_user(:admin, org), auditor: authz_user(:auditor, org), member: authz_user(:manager, org) }.each do |tier, user|
      tables.select { |table| table.visible_to_tier?(tier) }.each do |table|
        expect { run_as(user, "SELECT * FROM #{table.table_name}") }.not_to raise_error
      end
    end
  end

  # A row is only as current as the least-followed thing it reads. Every
  # model a table loads has to be one it's refreshed by (`source`,
  # `refresh_when`) or one it says it doesn't follow (`refresh_ignores`).
  it "say what happens when each model they read changes" do
    org = authz_org(:with_positive_balance)
    create(:card_grant, event: org)
    item = create(:ledger_item)
    item.tags << create(:tag, event: org)

    tables.each do |table|
      loaded = Set.new(table.preloaded_models)
      subscriber = ActiveSupport::Notifications.subscribe("instantiation.active_record") do |*, payload|
        loaded << (payload[:class_name].safe_constantize&.base_class&.name || payload[:class_name])
      end
      table.render(table.source.to_a)
      ActiveSupport::Notifications.unsubscribe(subscriber)

      unaccounted = loaded.to_a - table.accounted_models
      expect(unaccounted).to be_empty, "#{table.name} reads #{unaccounted.sort.to_sentence} but has no refresh_when or refresh_ignores for #{unaccounted.one? ? "it" : "them"}"
    end
  end

  it "notice a table that reads a model it doesn't account for" do
    table = Class.new(ApplicationTable) do
      def self.name = "ForgetfulTable"
      source { Event.includes(:organizer_positions, :plan) }
      refresh_when "Event::Plan", via: :event_id
    end

    expect(table.preloaded_models - table.accounted_models).to eq(["OrganizerPosition"])
  end

  it "only follow models that record when they were saved" do
    tables.flat_map(&:dependencies).each do |dependency|
      expect(dependency.model.column_names).to include("updated_at"), "#{dependency.model_name} has no updated_at, so the sweep can't follow it"
    end
  end

  it "never store a column a policy calls secret, or one that looks like a credential" do
    secrets = ApplicationPolicy.descendants.flat_map { |policy| policy.field_rules.select { |_, rule| rule == :secret }.keys }.map(&:to_s)

    tables.flat_map(&:stored_columns).each do |column|
      expect(secrets).not_to include(column.name)
      expect(column.name).not_to match(/password|secret|token|ciphertext|_bidx|ssn|\bdob\b|birthday|routing_number|account_number/)
    end
  end

  # A column that names a policy field is shown to exactly the roles that
  # policy's rule allows. The rule stays the source of truth; `staff:` and
  # `team:` are how the database is told, and this is what keeps them honest.
  describe "columns that name a policy field" do
    AgentDb::Registry.tables.each do |table|
      table.columns.select(&:policy).each do |column|
        policy_class, field = column.policy

        it "#{table.table_name}.#{column.name} matches #{policy_class}'s rule for #{field}" do
          org = authz_org(:with_positive_balance)
          record = create(policy_class.record_class.model_name.singular.to_sym, event: org)

          { reader: 1, member: 2, manager: 3 }.each do |role, level|
            allowed = policy_class.new(record, user: authz_user(role, org)).field_visible?(field)
            expect(column.team.present? && column.team_level <= level).to eq(allowed), "#{role}: policy says #{allowed}"
          end

          expect(column.visible_to_tier?(:auditor)).to eq(policy_class.new(record, user: authz_user(:auditor, org)).field_visible?(field)), "auditor"
          expect(column.visible_to_tier?(:admin)).to eq(policy_class.new(record, user: authz_user(:admin, org)).field_visible?(field)), "admin"
          expect(policy_class.new(record, user: authz_user(:outsider, org)).field_visible?(field)).to be(false)
        end
      end
    end
  end
end
