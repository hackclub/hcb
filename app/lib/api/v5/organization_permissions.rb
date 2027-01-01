# frozen_string_literal: true

module Api
  module V5
    # The `create_<object>` keys in an organization's `permissions`. Each part of
    # the API registers the ones for what it can create.
    module OrganizationPermissions
      Entry = Data.define(:key, :rule, :policy, :build, :scope, :feature)

      class << self
        # `build` gives an unsaved record for the organization, for the rule to judge.
        def register(key, rule:, build:, policy: nil, scope: nil, feature: nil)
          registered[key] = Entry.new(key:, rule:, policy:, build:, feature:, scope: scope || scope_for(key))
        end

        def all
          Registrations.load!
          registered.values
        end

        private

        def registered = @registered ||= {}

        def scope_for(key)
          resource = Openapi::Loader.registry["objects"].dig(key.to_s.delete_prefix("create_"), "scope")
          raise ArgumentError, "#{key}: pass scope:" if resource.nil?

          "#{resource}:write"
        end

      end
    end
  end
end
