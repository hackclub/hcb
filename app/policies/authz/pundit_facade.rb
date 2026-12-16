# frozen_string_literal: true

module Authz
  # Keeps Pundit callers working after a policy moves to Authz:
  #
  #   EventPolicy = Authz::PunditFacade.for(Authz::EventPolicy)
  #
  # Only `?` rules and Scope are forwarded. Keep `permitted_attributes` and
  # other helpers on the facade, in a block:
  #
  #   SponsorPolicy = Authz::PunditFacade.for(Authz::SponsorPolicy) do
  #     def permitted_attributes = ...
  #   end
  module PunditFacade
    def self.for(authz_class, &helpers)
      Class.new(::ApplicationPolicy) do
        define_singleton_method(:authz_class) { authz_class }

        # A fresh Authz policy per call: Action Policy keeps each rule's answer
        # on the policy, and Pundit reuses this facade for the whole request, so
        # a shared one would keep answering from before a record changed.
        PunditFacade.rules(authz_class).each do |rule|
          define_method(rule) { self.class.authz_class.new(record, **Authz.context_from_pundit(user)).apply(rule) }
        end

        const_set(:Scope, Class.new(::ApplicationPolicy::Scope) do
          define_method(:resolve) do
            authz_class.new(nil, **Authz.context_from_pundit(user)).apply_scope(scope, type: :active_record_relation)
          end
        end)

        class_eval(&helpers) if helpers
      end
    end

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
