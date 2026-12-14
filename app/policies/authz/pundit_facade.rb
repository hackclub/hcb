# frozen_string_literal: true

module Authz
  # Keeps Pundit callers working once a policy moves to Authz:
  #
  #   EventPolicy = Authz::PunditFacade.for(Authz::EventPolicy)
  #
  # `policy(@event).show?`, `authorize @event` and `EventPolicy.new(user, event)`
  # then answer from Authz::EventPolicy. Each rule goes through Action Policy's
  # `apply`, so pre-checks, aliases and `deny!` work as they do there. Rules the
  # Authz policy doesn't have fall back to Pundit's ApplicationPolicy (false).
  #
  # Delete a facade when nothing calls its Pundit name any more.
  module PunditFacade
    def self.for(authz_class)
      Class.new(::ApplicationPolicy) do
        define_singleton_method(:authz_class) { authz_class }

        def initialize(user, record)
          super
          @authz = self.class.authz_class.new(record, **Authz.context_from_pundit(user))
        end

        PunditFacade.rules(authz_class).each do |rule|
          define_method(rule) { @authz.apply(rule) }
        end

        const_set(:Scope, Class.new(::ApplicationPolicy::Scope) do
          define_method(:resolve) do
            authz_class.new(nil, **Authz.context_from_pundit(user)).apply_scope(scope, type: :active_record_relation)
          end
        end)
      end
    end

    # The rules an Authz policy answers: the predicates it defines, and its
    # aliases whose target it defines.
    def self.rules(authz_class)
      own = authz_class.public_instance_methods.select { it.end_with?("?") } -
            Authz::ApplicationPolicy.public_instance_methods
      aliases = authz_class.rules_aliases.filter_map do |rule, target|
        rule if rule.end_with?("?") && target && authz_class.public_method_defined?(target)
      end
      (own + aliases).uniq
    end
  end
end
