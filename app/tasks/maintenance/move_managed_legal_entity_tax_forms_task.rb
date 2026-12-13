# frozen_string_literal: true

module Maintenance
  # Before managed legal entities could take their tax information from the
  # recipient's own legal entity (LegalEntity#tax_legal_entity), a recipient
  # paid through a managed entity filed their tax form on that managed entity.
  # This moves each such form to the recipient's own active legal entity with the
  # same TIN, then links the managed entity to that entity.
  #
  # Left where they are:
  # - forms the organization entered (source: manual), which never belong on the
  #   recipient's own entity;
  # - forms with no TIN (never completed, or completed before TINs were imported);
  # - forms whose TIN (and, if it has one, entity type) none of the recipient's
  #   active entities have, or more than one of them has.
  #
  # A managed entity is linked only once no completed form of its own remains,
  # and an archived one only if the link wouldn't change its entity type (which
  # would recompute requires_tax_form on payments that already went out).
  class MoveManagedLegalEntityTaxFormsTask < MaintenanceTasks::Task
    def collection
      LegalEntity.managed
                 .where(tax_legal_entity_id: nil)
                 .where(id: movable_forms.select(:legal_entity_id))
    end

    def process(managed_le)
      ActiveRecord::Base.transaction do
        managed_le.lock!

        targets = managed_le.recipient_legal_entities.where.not(tin_hash: nil).to_a
        next if targets.empty?

        moved = movable_forms.where(legal_entity: managed_le).order(:created_at).filter_map do |form|
          target = target_for(form, targets:, managed_le:)
          next if target.nil?

          form.update!(legal_entity: target)
          form
        end

        link!(managed_le, moved:)
      end
    end

    private

    def movable_forms
      Tax::Form.where.not(source: :manual).where.not(tin_hash: nil)
    end

    def target_for(form, targets:, managed_le:)
      candidates = targets.select { |le| le.tin_hash == form.tin_hash }
      candidates = candidates.select { |le| le.entity_type == (form.entity_type || managed_le.entity_type) } if candidates.many? || form.entity_type.present?

      candidates.sole if candidates.one?
    end

    def link!(managed_le, moved:)
      return if managed_le.tax_forms.completed.not_discarded.exists?

      # The entity that now holds the managed entity's most recent completed form.
      latest = moved.select { |form| form.completed? }.max_by { |form| [form.completed_at, form.created_at] }
      target = latest&.legal_entity
      return if target.nil?
      return if managed_le.tin_hash.present? && managed_le.tin_hash != target.tin_hash
      return if managed_le.archived? && managed_le.entity_type != target.entity_type

      managed_le.link_tax_legal_entity!(target)
    end

  end
end
