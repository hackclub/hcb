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

  end
end
