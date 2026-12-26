# frozen_string_literal: true

module AdminMcp
  # What one connection may see, worked out fresh for every request.
  #
  # Two things narrow it, and both end up as the same lists of ids:
  # - not being staff, or pretending not to be (R8): only the organizations
  #   the person is on, and the ones under those
  # - the limits they put on this agent (R6): only those records
  #
  # Every virtual table asks here which rows to include, so neither can be
  # forgotten for one table.
  class Access
    attr_reader :connection

    def initialize(connection)
      @connection = connection
    end

    def user = connection.effective_user

    # Follows the person's role right now, and "pretend not to be an admin".
    def staff? = user.auditor?

    def limited? = connection.limits.present?

    # Whether any rows are left out, which decides how the SQL is fenced (see Reader).
    def filtered? = !staff? || limited?

    def mode
      base = staff? ? user.access_level : "regular user"
      limited? ? "#{base}, limited to chosen records" : base
    end

    # A SQL condition for rows that belong to an organization, and optionally to
    # a card grant or a contract. nil means every row; false means none, ever.
    #
    # `own` is a condition for rows that are the person's own, wherever they are.
    # It's left out when the agent is limited to chosen records.
    def condition(organization: nil, card_grant: nil, contract: nil, own: nil)
      return nil unless filtered?

      parts = []
      parts << any_of(organization, organization_ids) if organization
      parts << any_of(card_grant, limit_ids("card_grants")) if card_grant
      parts << any_of(contract, limit_ids("contracts")) if contract
      parts << own if own && !limited?
      parts.compact!
      parts.empty? ? false : "(#{parts.join(" OR ")})"
    end

    # Organizations whose rows are visible, or nil for all of them.
    def organization_ids
      return @organization_ids if defined?(@organization_ids)

      limits = limited? ? connection.limits.fetch("organizations", []) : nil
      @organization_ids = staff? ? limits : [member_organization_ids, limits].compact.reduce(:&)
    end

    def includes_organization?(id) = organization_ids.nil? || organization_ids.include?(id)

    private

    # A position on an organization reaches everything under it, at least to read
    # (Authz::Membership).
    def member_organization_ids
      roots = OrganizerPosition.where(user_id: user.id).select(:event_id)
      Event.where(id: Event.self_and_descendant_ids(roots)).ids
    end

    # A grant or contract only counts if the person can see it themselves.
    def limit_ids(kind)
      ids = connection.limits&.fetch(kind, nil)
      return if ids.blank?
      return ids if staff?

      model, rule = { "card_grants" => [CardGrant, :show?], "contracts" => [Contract, nil] }.fetch(kind)
      return [] if rule.nil?

      model.where(id: ids).select { |record| Authz.for(user).allowed_to?(rule, record) }.map(&:id)
    end

    def any_of(column, ids)
      return if ids.nil?

      ids.empty? ? "FALSE" : "#{column} IN (#{ids.map { |id| Integer(id) }.join(", ")})"
    end

  end
end
