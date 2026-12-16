# frozen_string_literal: true

module Authz
  # ActionPolicy::Base without its Defaults rules (index?, create? and manage?
  # as false, manage? for anything undefined), so a missing rule raises
  # instead of quietly denying. Keeps Pundit's new? and edit? aliases.
  class Base < ActionPolicy::Base
    undef_method :index?, :create?, :manage?

    default_rule nil
    alias_rule :new?, to: :create?
    alias_rule :edit?, to: :update?

    # new? without create? raises UnknownRule, not NoMethodError.
    def resolve_rule(activity)
      super.tap { |rule| raise ActionPolicy::UnknownRule.new(self, activity) unless respond_to?(rule) }
    end

    # Ask the rule every time. Action Policy keeps one policy per record for
    # the request and caches each rule's answer on it (CachedApply), so after
    # the record changes a second check would answer from before the change.
    # Pundit asks again. Clear before super: a rule that checks its own
    # record calls apply_r again, and CachedApply writes into this hash after.
    # (A `cache :rule` store, if one is ever added, would still need its own.)
    def apply_r(rule)
      @__rules_cache__ = nil
      super
    end

  end
end
