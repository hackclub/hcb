# frozen_string_literal: true

module AgentDb
  # One column of an agent table: what it's called, what it means, who sees
  # it, and how to read it off a record.
  class Column
    TYPES = {
      text: "text",
      bigint: "bigint",
      integer: "integer",
      boolean: "boolean",
      numeric: "numeric",
      date: "date",
      timestamp: "timestamptz",
      text_array: "text[]",
      json: "jsonb",
    }.freeze

    STAFF = %i[auditor admin].freeze

    attr_reader :name, :type, :description, :staff, :team, :of, :policy, :references, :value

    # staff:  :auditor (auditors and admins, the default) or :admin
    # team:   the lowest organization role that sees it (:reader, :member,
    #         :manager), or nil when no one outside staff does (the default)
    # of:     on a row that belongs to several organizations, the one whose
    #         role counts for this column (a name given to `team_rows`).
    #         Without it, the highest role held in any of them counts.
    # policy: [PolicyClass, :field] when ApplicationPolicy declares a rule
    #         for the field this column shows. spec/agent_db/tables_spec.rb
    #         checks `staff:` and `team:` against that rule for every role.
    # sensitive: declared so agents know it exists, but never stored (bank
    #         account numbers, birthdays, tax IDs, home addresses).
    def initialize(name, type, description, staff: :auditor, team: nil, of: nil, policy: nil, references: nil, user_written: false, sensitive: false, &value)
      @name = name.to_s
      @type = type
      @description = description.to_s.squish
      @staff = staff
      @team = team
      @of = of&.to_sym
      @policy = policy
      @references = references&.to_s
      @user_written = user_written
      @sensitive = sensitive
      @value = value || proc { |record| record.public_send(name) }

      validate!
    end

    def user_written? = @user_written
    def sensitive? = @sensitive
    def stored? = !sensitive?
    def sql_type = TYPES.fetch(type)

    def visible_to_tier?(tier)
      return false if sensitive?

      case tier
      when :admin then true
      when :auditor then staff == :auditor
      when :member then team.present?
      end
    end

    # The organization role a member needs, as the number views compare.
    def team_level = team && ORG_ROLES.fetch(team)

    # Who sees it, for `describe` to tell an agent why a column isn't there.
    def audience
      return "nobody through an agent yet (sensitive)" if sensitive?

      [staff == :admin ? "HCB admins" : "HCB admins and auditors", team && "#{of ? "the #{of} organization's" : "the organization's"} #{team}s and above"].compact.to_sentence
    end

    private

    def validate!
      raise ArgumentError, "#{name}: unknown type #{type.inspect}" unless sensitive? || TYPES.key?(type)
      raise ArgumentError, "#{name}: staff: must be :auditor or :admin" unless STAFF.include?(staff)
      raise ArgumentError, "#{name}: team: must be one of #{ORG_ROLES.keys.inspect}" unless team.nil? || ORG_ROLES.key?(team)
      raise ArgumentError, "#{name}: of: needs team:" if of && team.nil?
      raise ArgumentError, "#{name}: names must be lowercase snake_case" unless name.match?(/\A[a-z][a-z0-9_]*\z/)
      raise ArgumentError, "#{name}: every column needs a description, agents read it" if description.blank?
      raise ArgumentError, "#{name}: money is :bigint cents" if name.end_with?("_cents") && type != :bigint
      raise ArgumentError, "#{name}: a time is :timestamp" if name.end_with?("_at") && type != :timestamp && !sensitive?
    end

  end
end
