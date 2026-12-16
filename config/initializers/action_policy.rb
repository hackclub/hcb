# frozen_string_literal: true

# Lets Pundit and Action Policy run side by side while policies move to
# app/policies/authz. spec/authz/coexistence_spec.rb checks each setting.

ActionPolicy.enforce_predicate_rules_naming = true

# Skip Pundit's `policy_class` hook, and let STI subclasses use their parent's
# policy.
sti_parent_lookup = lambda do |record, namespace: nil, strict_namespace: false, **|
  klass = if record.is_a?(ActiveRecord::Relation) then record.model
          elsif record.is_a?(Module) then record
          else record.class
          end
  next unless klass.is_a?(Class) && klass < ActiveRecord::Base

  parents = klass.ancestors.grep(Class).drop(1).take_while { it != ApplicationRecord }
  parents.lazy.filter_map do |parent|
    ActionPolicy::LookupChain.send(:lookup_within_namespace, "#{parent.name}Policy", namespace, strict: strict_namespace)
  end.first
end

# Every lookup stays in Authz, whoever calls it (controllers, policies,
# channels, ActionPolicy.lookup), so it never finds a Pundit policy or any
# other class outside Authz. A namespace inside Authz is kept, and strict, so
# it doesn't fall back to a broader policy. Wrap any probe added here too.
in_authz = lambda do |probe|
  lambda do |record, namespace: nil, **options|
    namespace = Authz unless namespace.is_a?(Module) && (namespace == Authz || namespace.name&.start_with?("Authz::"))
    probe.call(record, **options, namespace:, strict_namespace: true)
  end
end

ActionPolicy::LookupChain.chain = [
  ActionPolicy::LookupChain::SYMBOL_LOOKUP,
  ActionPolicy::LookupChain::CLASSIFY_SYMBOL_LOOKUP,
  ActionPolicy::LookupChain::INFER_FROM_CLASS,
  sti_parent_lookup
].map(&in_authz)

# Action Policy sets Relation#policy_class to nil, which breaks Pundit's
# policy_scope. Answer what Pundit would find. Remove with Pundit.
ActiveSupport.on_load(:active_record) do
  ActiveRecord::Relation.prepend(Module.new do
    def policy_class = Pundit::PolicyFinder.new(klass).policy
  end)
end

# The railtie includes Action Policy in ActionController::Base only. Include it
# in ActionController::API too, so its public methods aren't actions of every
# API controller.
ActiveSupport.on_load(:action_controller_api) do
  include ActionPolicy::Controller
end
