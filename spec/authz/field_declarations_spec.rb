# frozen_string_literal: true

require "rails_helper"

# Every encrypted field, and every column whose name looks sensitive, must be
# declared in its model's policy as public_field, sensitive or secret.
# Fields not declared yet are in undeclared_fields.txt, which may only shrink:
# a new column fails here until someone decides who may see it.
#
# After declaring fields, remove them from the list, or regenerate it:
#   UPDATE_BASELINE=1 bin/rspec spec/authz/field_declarations_spec.rb
RSpec.describe "Field declarations" do
  baseline_path = Rails.root.join("spec/authz/undeclared_fields.txt")
  sensitive_name = /email|phone|account_number|routing|bic_code|iban|ssn|tax_id|\btin\b|(?:\A|_)tel\z|birthday|date_of_birth|address|password|token|secret|last4/
  not_sensitive = /_at\z|(?<!tax)_id\z|_bidx\z|_ciphertext\z|_check\z|verified|bypassed|enabled|notification|should_be/

  let(:baseline) { baseline_path.read.lines.map(&:strip).reject { it.empty? || it.start_with?("#") }.to_set }

  before(:all) { Rails.application.eager_load! }

  # Skips policies other specs make on the fly.
  let(:declaring_policies) do
    ApplicationPolicy.descendants.select { it.field_rules.any? && it.name&.safe_constantize == it }
  end

  # A declaration on a base class covers its STI subclasses.
  let(:declared) do
    by_model = declaring_policies.to_h { [it.record_class, it.field_rules.keys.map(&:to_s)] }

    ApplicationRecord.descendants.flat_map do |model|
      model.ancestors.grep(Class).flat_map { by_model.fetch(it, []) }.map { "#{model.name}##{it}" }
    end.to_set
  end

  let(:needs_declaration) do
    ApplicationRecord.descendants.reject(&:abstract_class?).flat_map do |model|
      next [] unless model.table_exists?

      encrypted = (model.try(:lockbox_attributes)&.keys || []).map(&:to_s)
      encrypted += (model.try(:encrypted_attributes) || []).map(&:to_s)
      storage = encrypted.flat_map { ["#{it}_ciphertext", "#{it}_bidx"] }
      by_name = model.column_names.grep(sensitive_name) - storage - model.column_names.grep(not_sensitive)

      (encrypted + by_name).uniq.map { "#{model.name}##{it}" }
    end.to_set
  end

  if ENV["UPDATE_BASELINE"]
    it "rewrites the list of fields not declared yet" do
      header = baseline_path.read.lines.take_while { it.start_with?("#") }.join
      baseline_path.write("#{header}#{(needs_declaration - declared).sort.join("\n")}\n")
    end
  end

  it "declares every encrypted or sensitive-looking field, or lists it as not declared yet" do
    missing = needs_declaration - declared - baseline

    expect(missing).to be_empty, <<~MSG
      Declare these in their model's policy (public_field, sensitive or secret):
        #{missing.sort.join("\n  ")}
    MSG
  end

  it "lists nothing that's already declared or gone, so the list only shrinks" do
    stale = baseline - (needs_declaration - declared)

    expect(stale).to be_empty, "Remove from #{baseline_path.basename}:\n  #{stale.sort.join("\n  ")}"
  end

  it "declares only fields the model has" do
    unknown = declaring_policies.flat_map do |policy|
      model = policy.record_class
      # Rails only defines an attribute's reader once something needs one
      model.define_attribute_methods if model < ApplicationRecord
      (policy.field_rules.keys - policy.api_fields).reject { model.method_defined?(it) }.map { "#{policy.name}: #{model.name}##{it}" }
    end

    expect(unknown).to be_empty
  end

  it "names a rule its policy has for every sensitive field" do
    unknown = declaring_policies.flat_map do |policy|
      rules = policy.field_rules.values.uniq - %i[public secret]
      rules.reject { policy.method_defined?(it) || policy.lookup_alias(it) }.map { "#{policy.name}##{it}" }
    end

    expect(unknown).to be_empty
  end
end
