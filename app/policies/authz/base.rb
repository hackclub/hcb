# frozen_string_literal: true

module Authz
  # ActionPolicy::Base without what its Defaults module adds. Defaults defines
  # index?, create? and manage? as false and makes manage? the rule for
  # anything undefined, so a missing or misspelled rule quietly denies, and a
  # policy's `alias_rule :index?, to: :show?` loses to the inherited index?.
  #
  # Here a rule exists only if the policy defines or aliases it, and anything
  # else raises ActionPolicy::UnknownRule. The two aliases Pundit's base has
  # (new? to create?, edit? to update?) are kept.
  #
  # This subclasses ActionPolicy::Base rather than rebuilding it from modules,
  # so it keeps what the gem's Railtie adds to Base (scope matchers,
  # instrumentation).
  class Base < ActionPolicy::Base
    undef_method :index?, :create?, :manage?

    default_rule nil
    alias_rule :new?, to: :create?
    alias_rule :edit?, to: :update?

    # An alias whose target the policy doesn't define (new? without create?)
    # raises UnknownRule too, instead of NoMethodError.
    def resolve_rule(activity)
      super.tap { |rule| raise ActionPolicy::UnknownRule.new(self, activity) unless respond_to?(rule) }
    end

  end
end
