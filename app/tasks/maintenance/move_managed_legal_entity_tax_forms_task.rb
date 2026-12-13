# frozen_string_literal: true

module Maintenance
  # Before managed legal entities could take their tax information from the
  # recipient's own legal entity (LegalEntity#tax_legal_entity), a recipient
  # paid through a managed entity filed their tax form on that managed entity.
  # This moves each such form onto the recipient's own active legal entity with
  # the same TIN, creating that entity if the recipient doesn't have one, then
  # links the managed entity to it. A recipient who has never signed in gets a
  # user for their payee email, as Tax1099ImportService does, so their forms
  # have somewhere to go.
  #
  # Linking gives the managed entity its new entity's type. An active one that
  # has sent payments and would change type is archived and replaced with a
  # linked one instead, so those payments keep the type they were sent under
  # (MigratesLegalEntityPayees#link_or_replace_managed_legal_entity!).
  #
  # Forms the organization entered (source: manual) never belong on the
  # recipient's entity, and forms with no TIN (never completed, or completed
  # before TINs were imported) can't be matched to one, so both stay put.
  #
  # Each managed entity is all or nothing: if it can't be linked once its forms
  # have moved, none of them move, since a managed entity stripped of its forms
  # but not linked would have no tax information at all. That's the case when:
  # - it has no payee email;
  # - a personal form's TIN isn't the one on the recipient's personal entity (a
  #   user has only one active personal entity, so there's nowhere to put it);
  # - a completed form the organization entered stays on it;
  # - it has a TIN and none of its moved completed forms has that TIN;
  # - it's archived, has sent payments, and linking would change its type (it
  #   can't take the new type, and an archived entity isn't replaced).
  # Each skip is logged with its reason.
  class MoveManagedLegalEntityTaxFormsTask < MaintenanceTasks::Task
    include MigratesLegalEntityPayees

    def collection
      LegalEntity.managed
                 .where(tax_legal_entity_id: nil)
                 .where(id: movable_forms.select(:legal_entity_id))
    end

    def process(managed_le)
      # A savepoint, so skip!'s rollback undoes this entity's moves even inside
      # an outer transaction.
      ActiveRecord::Base.transaction(requires_new: true) do
        managed_le.lock!

        email = managed_le.payees.first&.email
        skip!(managed_le, "it has no payee email") if email.blank?

        recipient = User.find_or_create_by!(email:)

        moved = movable_forms.where(legal_entity: managed_le).order(:created_at).map do |form|
          target = target_for!(form, recipient:, managed_le:)
          skip!(managed_le, "form #{form.public_id}'s TIN isn't the one on the recipient's personal legal entity") if target.nil?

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

    # The recipient's own entity this form belongs on, created (or, for their
    # personal entity, given the form's TIN) if they don't have one yet. Nil
    # only when the form is personal and their personal entity has another TIN.
    def target_for!(form, recipient:, managed_le:)
      own = recipient.legal_entities.not_archived.where(managing_event_id: nil)
      same_tin = own.where(tin_hash: form.tin_hash).order(:created_at)

      # A form that predates entity-type import says nothing about its type,
      # but an entity of the recipient's with its TIN does. Failing that, it's
      # the type the organization gave the managed entity.
      if form.entity_type.nil?
        candidates = same_tin.to_a
        return candidates.sole if candidates.one?

        entity_type = managed_le.entity_type
        return candidates.find { |le| le.entity_type == entity_type } || candidates.first if candidates.any?
      else
        entity_type = form.entity_type
        existing = same_tin.find_by(entity_type:)
        return existing if existing
      end

      if entity_type == "person"
        personal = own.find_by(entity_type: :person)
        if personal.nil?
          return LegalEntity.create!(name: recipient.full_name, entity_type:, tin_hash: form.tin_hash, users: [recipient])
        end

        personal.with_lock { personal.update!(tin_hash: form.tin_hash) if personal.tin_hash.nil? }
        personal if personal.tin_hash == form.tin_hash
      else
        # The organization's name for them is the only name we have.
        LegalEntity.create!(name: managed_le.name, entity_type:, tin_hash: form.tin_hash, users: [recipient])
      end
    end

    def link!(managed_le, moved:)
      if managed_le.tax_forms.completed.not_discarded.exists?
        skip!(managed_le, "a completed form the organization entered stays on it")
      end

      completed = moved.select(&:completed?)
      # A managed entity with a TIN keeps it, so it links to the entity that now
      # holds a form with that TIN; one without links to its latest form's.
      completed = completed.select { |form| form.tin_hash == managed_le.tin_hash } if managed_le.tin_hash.present?
      target = completed.max_by { |form| [form.completed_at, form.created_at] }&.legal_entity

      skip!(managed_le, "none of its forms are completed with its TIN") if target.nil?

      if managed_le.archived? && managed_le.entity_type != target.entity_type && managed_le.payments.successful_or_sent.exists?
        skip!(managed_le, "it's archived, has sent payments, and linking would change its type")
      end

      link_or_replace_managed_legal_entity!(managed_le, tax_legal_entity: target)
    end

    def skip!(managed_le, reason)
      Rails.logger.info("#{self.class.name}: left managed legal entity #{managed_le.hashid} as it is: #{reason}")
      raise ActiveRecord::Rollback
    end

  end
end
