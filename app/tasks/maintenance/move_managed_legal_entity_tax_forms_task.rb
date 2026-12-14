# frozen_string_literal: true

module Maintenance
  # Moves tax forms recipients filed on managed legal entities onto the
  # recipient's own legal entity with the same TIN (creating it, and a user, if
  # needed), then links the managed entity to it. Organization-entered forms,
  # forms without a TIN, and discarded forms stay put. Forms filed before the
  # payee's email last changed are discarded.
  #
  # Each managed entity is all or nothing: if it can't be linked afterwards, no
  # forms move. Skips are logged with a reason.
  class MoveManagedLegalEntityTaxFormsTask < MaintenanceTasks::Task
    include MigratesLegalEntityPayees

    class Skip < StandardError; end

    # kind: :existing, :personal (found or created), or :new.
    Destination = Data.define(:kind, :entity_type, :tin_hash, :legal_entity)

    Plan = Data.define(:email, :moves, :link_destination)

    def collection
      LegalEntity.managed
                 .where(tax_legal_entity_id: nil)
                 .where(id: movable_forms.select(:legal_entity_id))
    end

    def process(managed_le)
      # Committed separately, so discards stand even if linking is skipped.
      ActiveRecord::Base.transaction(requires_new: true) do
        managed_le.lock!
        discard_forms_filed_before_email_change!(managed_le)
      end

      plan = plan_for(managed_le)

      # Re-plan under lock in case anything changed.
      ActiveRecord::Base.transaction(requires_new: true) do
        lock_in_link_order!(managed_le, plan)

        raise Skip, "it was linked while this ran" if managed_le.linked_tax_legal_entity?
        raise Skip, "something it was planned against changed while this ran" unless plan_for(managed_le) == plan

        apply!(managed_le, plan)
      end
    rescue Skip => e
      Rails.logger.info("#{self.class.name}: left managed legal entity #{managed_le.hashid} unlinked: #{e.message}")
    end

    private

    # Same lock order as LegalEntity#link_tax_legal_entity!.
    def lock_in_link_order!(managed_le, plan)
      recipient = User.find_by(email: plan.email)
      existing = plan.moves.map { |_, destination| destination.legal_entity }
      existing << LegalEntity.active_owned_by(recipient).find_by(entity_type: :person) if plan.moves.any? { |_, destination| destination.kind == :personal }

      existing.compact.uniq.sort_by(&:id).each(&:lock!)
      managed_le.lock!
      managed_le.payees.lock.load
    end

    def movable_forms
      Tax::Form.not_discarded.where.not(source: :manual).where.not(tin_hash: nil)
    end

    def discard_forms_filed_before_email_change!(managed_le)
      email_changed_at = PaperTrail::Version.where(item_type: "Payee", item_id: managed_le.payees.select(:id), event: "update")
                                            .where("object_changes -> 'email' IS NOT NULL")
                                            .maximum(:created_at)
      return if email_changed_at.nil?

      Tax::Form.where(legal_entity: managed_le)
               .not_discarded
               .where.not(source: :manual)
               .where(created_at: ...email_changed_at)
               .find_each do |form|
        form.mark_discarded!
        Rails.logger.info("#{self.class.name}: discarded form #{form.public_id} on managed legal entity #{managed_le.hashid}: filed before its payee's email changed")
      end
    end

    # Raises Skip if the managed entity couldn't be linked afterwards.
    def plan_for(managed_le)
      email = managed_le.managed_recipient_email
      raise Skip, "it has no payee email" if email.blank?

      recipient = User.find_by(email:)
      forms = movable_forms.where(legal_entity: managed_le).order(:created_at).to_a

      if Tax::Form.where(legal_entity: managed_le).completed.not_discarded.where.not(id: forms.map(&:id)).exists?
        raise Skip, "a completed form that can't move (entered by the organization, or with no TIN) stays on it"
      end

      personal_tin = LegalEntity.active_owned_by(recipient).find_by(entity_type: :person)&.tin_hash

      moves = forms.map do |form|
        destination = destination_for(form, recipient:, managed_le:)

        if destination.kind == :personal
          personal_tin ||= form.tin_hash
          raise Skip, "form #{form.public_id}'s TIN isn't the one on the recipient's personal legal entity" if personal_tin != form.tin_hash
        end

        [form, destination]
      end

      # Link to where the latest completed form (with its TIN, if it has one) goes.
      completed = moves.select { |form, _| form.completed? }
      completed = completed.select { |form, _| form.tin_hash == managed_le.tin_hash } if managed_le.tin_hash.present?
      _, link_destination = completed.max_by { |form, _| [form.completed_at, form.created_at] }

      raise Skip, "none of its forms are completed with its TIN" if link_destination.nil?

      if managed_le.archived? && managed_le.entity_type != link_destination.entity_type && managed_le.payments.successful_or_sent.exists?
        raise Skip, "it's archived, has sent payments, and linking would change its type"
      end

      Plan.new(email:, moves:, link_destination:)
    end

    def destination_for(form, recipient:, managed_le:)
      same_tin = LegalEntity.active_owned_by(recipient).where(tin_hash: form.tin_hash).order(:created_at).to_a

      # Typeless forms take the type of a matching entity, else the managed entity's.
      if form.entity_type.nil?
        if same_tin.any?
          existing = same_tin.one? ? same_tin.sole : (same_tin.find { |le| le.entity_type == managed_le.entity_type } || same_tin.first)
          return Destination.new(kind: :existing, entity_type: existing.entity_type, tin_hash: form.tin_hash, legal_entity: existing)
        end

        entity_type = managed_le.entity_type
      else
        entity_type = form.entity_type
        existing = same_tin.find { |le| le.entity_type == entity_type }
        return Destination.new(kind: :existing, entity_type:, tin_hash: form.tin_hash, legal_entity: existing) if existing
      end

      kind = entity_type == "person" ? :personal : :new
      Destination.new(kind:, entity_type:, tin_hash: form.tin_hash, legal_entity: nil)
    end

    def apply!(managed_le, plan)
      recipient = User.find_or_create_by!(email: plan.email)

      legal_entities = Hash.new { |hash, destination| hash[destination] = legal_entity_for!(destination, recipient:, managed_le:) }

      plan.moves.each { |form, destination| form.update!(legal_entity: legal_entities[destination]) }

      link_or_replace_managed_legal_entity!(managed_le, tax_legal_entity: legal_entities[plan.link_destination])
    end

    def legal_entity_for!(destination, recipient:, managed_le:)
      case destination.kind
      when :existing
        destination.legal_entity
      when :personal
        personal = LegalEntity.active_owned_by(recipient).find_by(entity_type: :person)
        return LegalEntity.create!(name: recipient.full_name, entity_type: :person, tin_hash: destination.tin_hash, users: [recipient]) if personal.nil?

        personal.with_lock { personal.update!(tin_hash: destination.tin_hash) if personal.tin_hash.nil? }
        raise Skip, "the recipient's personal legal entity was given another TIN" if personal.tin_hash != destination.tin_hash

        personal
      when :new
        LegalEntity.create!(name: managed_le.name, entity_type: destination.entity_type, tin_hash: destination.tin_hash, users: [recipient])
      end
    end

  end
end
