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
  # before TINs were imported) can't be matched to one, so both stay put, as do
  # discarded forms.
  #
  # A form the recipient filed before the organization changed the payee's
  # email was filed by whoever had the old address, which may not be the
  # recipient at all. Such a form is bad data: it's discarded, never moved, so
  # nobody else's TIN ends up on the recipient's entity. This happens first,
  # whether or not the managed entity can then be linked.
  #
  # Each managed entity is all or nothing, decided before anything is written:
  # where each form goes and whether the managed entity can then be linked are
  # worked out first, and if it can't be linked, nothing moves. A managed entity
  # stripped of its forms but not linked would have no tax information at all
  # (or a form with another TIN left behind as its mismatch). That's the case when:
  # - it has no payee email;
  # - a personal form's TIN isn't the one on the recipient's personal entity (a
  #   user has only one active personal entity, so there's nowhere to put it);
  # - a completed form that can't move (one the organization entered, or one
  #   with no TIN) stays on it;
  # - it has a TIN and none of its completed forms has that TIN;
  # - it's archived, has sent payments, and linking would change its type (it
  #   can't take the new type, and an archived entity isn't replaced).
  # Each skip is logged with its reason.
  #
  # Locks are taken in the order every live path that links or replaces takes
  # them (LegalEntity#link_tax_legal_entity!): the unmanaged entities first,
  # then the managed entity, then its payees. Planning needs no locks, so the
  # plan is made, those locks taken, and the plan made again: if anything it
  # depends on changed in between (the recipient linked it themselves, say),
  # the managed entity is skipped.
  class MoveManagedLegalEntityTaxFormsTask < MaintenanceTasks::Task
    include MigratesLegalEntityPayees

    class Skip < StandardError; end

    # Where a form goes: an entity the recipient already has (:existing), their
    # personal entity, given the form's TIN if it has none yet or created if
    # they have none (:personal), or a new entity of theirs (:new).
    Destination = Data.define(:kind, :entity_type, :tin_hash, :legal_entity)

    Plan = Data.define(:email, :moves, :link_destination)

    def collection
      LegalEntity.managed
                 .where(tax_legal_entity_id: nil)
                 .where(id: movable_forms.select(:legal_entity_id))
    end

    def process(managed_le)
      # Committed on its own, so the discards stand whether or not the managed
      # entity can then be linked. Locks only the managed entity, then the
      # forms, which is the order linking takes them in too.
      ActiveRecord::Base.transaction(requires_new: true) do
        managed_le.lock!
        discard_forms_filed_before_email_change!(managed_le)
      end

      plan = plan_for(managed_le)

      # A savepoint, so a failure undoes this entity's moves even inside an
      # outer transaction.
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

    # Every row the plan writes to that someone else could be changing, in the
    # order linking takes them: the recipient's existing entities it moves forms
    # onto or links to (by id, so two of these never wait on each other), then
    # the managed entity, then its payees. Each lock reloads its row, so the
    # plan is then checked against what's committed.
    def lock_in_link_order!(managed_le, plan)
      recipient = User.find_by(email: plan.email)
      existing = plan.moves.map { |_, destination| destination.legal_entity }
      existing << own_legal_entities(recipient).find_by(entity_type: :person) if plan.moves.any? { |_, destination| destination.kind == :personal }

      existing.compact.uniq.sort_by(&:id).each(&:lock!)
      managed_le.lock!
      managed_le.payees.lock.load
    end

    def movable_forms
      Tax::Form.not_discarded.where.not(source: :manual).where.not(tin_hash: nil)
    end

    # Forms the recipient filed (not the organization) before the last time the
    # organization changed any of the managed entity's payees' emails.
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

    def own_legal_entities(recipient)
      return LegalEntity.none if recipient.nil?

      recipient.legal_entities.not_archived.where(managing_event_id: nil)
    end

    # Works out every move and the link without writing anything, raising Skip
    # if the managed entity couldn't be linked afterwards.
    def plan_for(managed_le)
      email = managed_le.payees.first&.email
      raise Skip, "it has no payee email" if email.blank?

      # Nil if the recipient has never signed in; apply! creates them a user.
      recipient = User.find_by(email:)
      forms = movable_forms.where(legal_entity: managed_le).order(:created_at).to_a

      if Tax::Form.where(legal_entity: managed_le).completed.not_discarded.where.not(id: forms.map(&:id)).exists?
        raise Skip, "a completed form that can't move (entered by the organization, or with no TIN) stays on it"
      end

      # The TIN the recipient's personal entity has, or will once a form gives it one.
      personal_tin = own_legal_entities(recipient).find_by(entity_type: :person)&.tin_hash

      moves = forms.map do |form|
        destination = destination_for(form, recipient:, managed_le:)

        if destination.kind == :personal
          personal_tin ||= form.tin_hash
          raise Skip, "form #{form.public_id}'s TIN isn't the one on the recipient's personal legal entity" if personal_tin != form.tin_hash
        end

        [form, destination]
      end

      # A managed entity with a TIN keeps it, so it links to where a form with
      # that TIN goes; one without links to where its latest form goes.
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
      same_tin = own_legal_entities(recipient).where(tin_hash: form.tin_hash).order(:created_at).to_a

      # A form that predates entity-type import says nothing about its type,
      # but an entity of the recipient's with its TIN does. Failing that, it's
      # the type the organization gave the managed entity.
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

      # Forms going to the same place share the one entity created for them.
      legal_entities = Hash.new { |hash, destination| hash[destination] = legal_entity_for!(destination, recipient:, managed_le:) }

      plan.moves.each { |form, destination| form.update!(legal_entity: legal_entities[destination]) }

      link_or_replace_managed_legal_entity!(managed_le, tax_legal_entity: legal_entities[plan.link_destination])
    end

    def legal_entity_for!(destination, recipient:, managed_le:)
      case destination.kind
      when :existing
        destination.legal_entity
      when :personal
        personal = own_legal_entities(recipient).find_by(entity_type: :person)
        return LegalEntity.create!(name: recipient.full_name, entity_type: :person, tin_hash: destination.tin_hash, users: [recipient]) if personal.nil?

        personal.with_lock { personal.update!(tin_hash: destination.tin_hash) if personal.tin_hash.nil? }
        # Planned against a personal entity with no TIN, which got one since.
        raise Skip, "the recipient's personal legal entity was given another TIN" if personal.tin_hash != destination.tin_hash

        personal
      when :new
        # The organization's name for them is the only name we have.
        LegalEntity.create!(name: managed_le.name, entity_type: destination.entity_type, tin_hash: destination.tin_hash, users: [recipient])
      end
    end

  end
end
