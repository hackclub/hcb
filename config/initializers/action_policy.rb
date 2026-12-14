# frozen_string_literal: true

# HCB is moving from Pundit to Action Policy one policy at a time. New policies
# live in app/policies/authz; the Pundit ones stay where they are until they
# move. These settings let both gems run side by side. Both gems are pinned in
# the Gemfile, and spec/authz/coexistence_spec.rb checks each setting here
# still does its job, so re-check this file when either gem is upgraded.

# A rule name without "?" raises instead of quietly falling back.
ActionPolicy.enforce_predicate_rules_naming = true

# Finding policies:
# - A model's `policy_class` method is Pundit's hook and points at a Pundit
#   class, so Action Policy's probes for it are dropped. Controllers look in
#   Authz only (see ApplicationController#authorization_namespace).
# - A subclass that shares its parent's table (STI) and has no policy of its
#   own uses its parent's, as Pundit's policies do today.
sti_parent_lookup = lambda do |record, namespace: nil, strict_namespace: false, **|
  klass = record.is_a?(Module) ? record : record.class
  next unless klass.is_a?(Class) && klass < ActiveRecord::Base

  parents = klass.ancestors.grep(Class).drop(1).take_while { it != ApplicationRecord }
  parents.lazy.filter_map do |parent|
    ActionPolicy::LookupChain.send(:lookup_within_namespace, "#{parent.name}Policy", namespace, strict: strict_namespace)
  end.first
end

ActionPolicy::LookupChain.chain = [
  ActionPolicy::LookupChain::SYMBOL_LOOKUP,
  ActionPolicy::LookupChain::CLASSIFY_SYMBOL_LOOKUP,
  ActionPolicy::LookupChain::INFER_FROM_CLASS,
  sti_parent_lookup
]

# Action Policy defines Relation#policy_class as nil, and Pundit reads that as
# "this list has no policy", which breaks every `policy_scope(relation)`.
# Until Pundit is gone, a relation answers what Pundit would have found. The
# Authz lookup above never calls policy_class, so Action Policy isn't affected.
ActiveSupport.on_load(:active_record) do
  ActiveRecord::Relation.prepend(Module.new do
    def policy_class = Pundit::PolicyFinder.new(klass).policy
  end)
end
