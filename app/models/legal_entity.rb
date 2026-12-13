# frozen_string_literal: true

# == Schema Information
#
# Table name: legal_entities
#
#  id                    :bigint           not null, primary key
#  archived_at           :datetime
#  banned_reason         :string
#  electronic_consent    :boolean
#  electronic_consent_at :datetime
#  entity_type           :string
#  name                  :string
#  tin_hash              :string
#  created_at            :datetime         not null
#  updated_at            :datetime         not null
#  managing_event_id     :bigint
#  tax_legal_entity_id   :bigint
#
# Indexes
#
#  index_legal_entities_on_managing_event_id    (managing_event_id)
#  index_legal_entities_on_tax_legal_entity_id  (tax_legal_entity_id)
#  index_legal_entities_on_tin_hash             (tin_hash)
#
# Foreign Keys
#
#  fk_rails_...  (tax_legal_entity_id => legal_entities.id)
#
# Check Constraints
#
#  legal_entities_tax_legal_entity_not_self           (tax_legal_entity_id IS NULL OR tax_legal_entity_id <> id)
#  legal_entities_tax_legal_entity_only_when_managed  (tax_legal_entity_id IS NULL OR managing_event_id IS NOT NULL)
#
class LegalEntity < ApplicationRecord
  include Hashid::Rails

  include PublicIdentifiable
  set_public_id_prefix :len

  has_paper_trail

  # Some legal entities will be managed by events,
  # if a payment was sent by manually inputting details
  belongs_to :managing_event, class_name: "Event", optional: true

  # A managed legal entity can defer its tax information to an unmanaged legal
  # entity (the payee's personal or business entity). Once linked, every tax read
  # on the managed entity (forms, TIN verification, 1099 aggregation) goes through
  # the linked entity, via #tax_entity. Forms an event uploads for a managed entity
  # stay attached to that managed entity, so nothing an event entered ever leaks
  # back onto the payee's own entity.
  belongs_to :tax_legal_entity, class_name: "LegalEntity", optional: true, inverse_of: :linked_managed_legal_entities
  has_many :linked_managed_legal_entities, class_name: "LegalEntity", foreign_key: :tax_legal_entity_id, inverse_of: :tax_legal_entity

  enum :entity_type, { person: "person", business: "business", corporation: "corporation" }

  has_many :legal_entity_users
  has_many :users, through: :legal_entity_users

  has_many :tax_forms, class_name: "Tax::Form"
  has_one :latest_tax_form, -> { where.not(aasm_state: :discarded).order(completed_at: :desc, created_at: :desc) }, inverse_of: :legal_entity, class_name: "Tax::Form"

  has_many :payees
  has_many :payments, through: :payees
  has_many :payroll_positions, through: :payees

  has_one :ledger, -> { where(primary: true) }, inverse_of: :legal_entity
  after_create :create_ledger

  has_many :payout_methods, class_name: "LegalEntity::PayoutMethod"
  # At most one default per entity is enforced by a partial unique index.
  has_one :default_payout_method, -> { where(default: true) }, class_name: "LegalEntity::PayoutMethod", inverse_of: :legal_entity

  scope :managed, -> { where.not(managing_event_id: nil) }
  scope :not_archived, -> { where(archived_at: nil) }

  validate :managing_event_cannot_change, on: :update
  validate :tin_hash_cannot_change, on: :update
  validate :tax_legal_entity_cannot_change, on: :update
  validate :tax_legal_entity_constraints, if: -> { tax_legal_entity_id.present? && (tax_legal_entity_id_changed? || entity_type_changed? || tin_hash_changed?) }
  validate :entity_type_matches_linked_managed_legal_entities, on: :update, if: :entity_type_changed?
  validate :entity_type_cannot_change_after_payments_sent, on: :update, if: :entity_type_changed?

  delegate :address_city, :address_country, :address_line1, :address_postal_code, :address_state, to: :tax_address_form, allow_nil: true

  after_update do
    if entity_type_previously_changed?
      payments.each(&:update_requires_tax_form)
    end
  end

  # A managed entity linked before this entity had a TIN picks it up as soon as
  # it is set, so its payments are aggregated under that TIN for 1099 reporting.
  after_update if: -> { tin_hash_previously_changed?(from: nil) } do
    linked_managed_legal_entities.where(tin_hash: nil).find_each { |le| le.update!(tin_hash:) }
  end

  # The legal entity whose tax information this one uses: the linked entity for
  # a linked managed entity, otherwise itself.
  def tax_entity
    tax_legal_entity || self
  end

  def linked_tax_legal_entity?
    tax_legal_entity_id.present?
  end

  # Before a linked entity has a TIN, its tax identity is just itself plus the
  # managed entities linked to it; Tax::IdentificationNumber handles that case.
  def tax_identification_number = Tax::IdentificationNumber.new(tin_hash: tax_entity.tin_hash, legal_entity: tax_entity)

  def managed?
    managing_event_id.present?
  end

  # Whether the payee of this managed entity still has to choose the legal
  # entity it defers its tax information to. A managed entity with its own
  # completed form (e.g. one the event uploaded) doesn't need one.
  def needs_tax_legal_entity?
    managed? && !linked_tax_legal_entity? && !archived? && tax_form_required? && !completed_tax_form?
  end

  # Links this managed entity to the unmanaged entity whose tax information it
  # will use from now on. The managed entity takes the linked entity's type (the
  # payee knows whether they are being paid as themselves or as a business, the
  # organizer may not) and TIN.
  #
  # A form the payee started on the managed entity itself before linking is
  # discarded: from now on, its tax information is read from the linked entity,
  # so finishing that form would only give the managed entity a TIN of its own
  # that disagrees with the link.
  #
  # Locks, each of which reloads what the link's validations check, in the
  # order every path that changes these rows takes them (the entity linked to,
  # then the managed entity, then its payee), so none of them can deadlock:
  # - the entity linked to, so it can't be archived or replaced
  #   (LegalEntitiesController#replace) after being checked;
  # - this entity, so it can't be linked twice;
  # - its payee, so its email can't change (PayeesController#update) after
  #   being checked against the entity linked to.
  def link_tax_legal_entity!(target)
    transaction do
      target.lock!
      lock!
      payees.lock.load

      tax_forms.where(aasm_state: [:pending, :sent]).find_each(&:mark_discarded!)
      update!(tax_legal_entity: target, entity_type: target.entity_type, tin_hash: tin_hash || target.tin_hash)
    end

    refresh_pending_contractors_payments!
  end

  # The user being paid through this managed entity: the one whose email its
  # payee has.
  def recipient
    return unless managed?

    email = payees.first&.email
    User.find_by(email:) if email.present?
  end

  # The recipient's own active legal entities a managed entity could take its
  # tax information from.
  def recipient_legal_entities
    user = recipient
    return LegalEntity.none if user.nil?

    user.legal_entities.not_archived.where(managing_event_id: nil)
  end

  # The active managed entities its organization pays the same recipient
  # through. When a managed entity is replaced (see
  # Admin::LegalEntitiesController#relink), its replacement is among them.
  def sibling_managed_legal_entities
    email = payees.first&.email
    return LegalEntity.none unless managed? && email.present?

    LegalEntity.managed
               .not_archived
               .where(managing_event_id:)
               .where.not(id:)
               .where(id: Payee.not_archived.where(email:).select(:legal_entity_id))
  end

  # Re-check onboarding for any of this entity's contractor positions that are
  # mid-onboarding and payments that are pending. Called when a step that lives
  # on the legal entity (tax form, payout method) completes. A tax step that
  # completes here also completes it for every managed entity linked to this one.
  def refresh_pending_contractors_payments!
    payments.pending_legal_entity.each(&:refresh_legal_entity_state!)

    Payroll::Position.joins(:payee)
                     .where(payees: { legal_entity_id: id }, aasm_state: :onboarding)
                     .find_each(&:refresh_onboarding_state!)

    linked_managed_legal_entities.not_archived.find_each(&:refresh_pending_contractors_payments!)
  end

  def payable?(requires_tax_form: true)
    pending_payable_requirements(requires_tax_form:).empty?
  end

  # Deliberately the latest *completed* form, not latest_tax_form. Keying
  # payability off latest form would strand every pending payment of anyone who took us up
  # on "start a new tax form".
  def pending_payable_requirements(requires_tax_form: true)
    form = latest_completed_tax_form

    {
      not_tin_banned: !tin_banned?,
      # A linked entity's tax information is its linked entity's, which can't
      # be used once that entity is archived.
      not_archived: !archived? && !tax_entity.archived?,
      form_present: !requires_tax_form || form.present?,
      form_not_mismatched: !requires_tax_form || mismatched_tax_form.nil? && entity_type_mismatched_tax_form.nil?,
      form_verified: !requires_tax_form || form&.tin_verified? || !requires_tax_verification?,
    }.reject { |k, done| done }.keys
  end

  def requires_tax_verification?
    return tax_legal_entity.requires_tax_verification? if linked_tax_legal_entity?

    form = latest_completed_tax_form
    form&.form_type == "W9" && tax_identification_number.predicted_to_be_over_threshold?
  end

  def latest_completed_tax_form
    return tax_legal_entity.latest_completed_tax_form if linked_tax_legal_entity?

    @latest_completed_tax_form ||= tax_forms.completed.order(completed_at: :desc, created_at: :desc).first
  end

  # Includes the payments and positions of managed entities linked to this one:
  # they're waiting on this entity's tax form.
  def tax_form_required?
    own_tax_form_required? || linked_managed_legal_entities.not_archived.any?(&:own_tax_form_required?)
  end

  # Whether this entity's own payments or positions need a tax form, leaving out
  # those of the managed entities linked to it.
  def own_tax_form_required?
    payments.where(aasm_state: [:pending_legal_entity, :under_review], requires_tax_form: true).exists? ||
      payroll_positions.onboarding.exists?
  end

  # Whether tax info has ever been completed. Distinct from latest_tax_form, which
  # a freshly started (still pending) form outranks, so it must drive the UI's
  # "you're set up" state or starting a new form would look like losing the old one.
  def completed_tax_form?
    latest_completed_tax_form.present?
  end

  def tin_banned?
    tax_identification_number.banned?
  end

  def display_name
    person? ? "Personal" : (name.presence || "Business")
  end

  # A completed form whose TIN is not the TIN this entity is already identified by.
  # Only forms that actually carry a fingerprint can mismatch: a pending form, a
  # failed one, and every form that predates TIN import all have a nil tin_hash,
  # and treating those as a mismatch would make the entity unpayable for no reason.
  def mismatched_tax_form
    return tax_legal_entity.mismatched_tax_form if linked_tax_legal_entity?
    return nil if tin_hash.nil?

    @mismatched_tax_form ||= tax_forms.not_discarded
                                      .completed
                                      .where.not(tin_hash: [nil, tin_hash])
                                      .order(completed_at: :desc, created_at: :desc)
                                      .first
  end

  # A completed, non-discarded form whose entity type disagrees with this entity's.
  # entity_type is fixed when the legal entity is created (a personal LE for a user,
  # a business payee created manually), so a form of the wrong type — a W-8BEN-E
  # filed against a personal legal entity, say — is a filing mistake that can never
  # identify it, and it blocks payability until the payee discards it. Forms that
  # predate entity-type import carry a nil entity_type and are ignored.
  def entity_type_mismatched_tax_form
    return tax_legal_entity.entity_type_mismatched_tax_form if linked_tax_legal_entity?

    @entity_type_mismatched_tax_form ||= tax_forms.not_discarded
                                                  .completed
                                                  .where.not(entity_type: [nil, entity_type])
                                                  .order(completed_at: :desc, created_at: :desc)
                                                  .first
  end

  # Forms 1099 are furnished as pages on HCB, so consenting on HCB itself
  # demonstrates the recipient can access them, as IRS Publication 1179 requires.
  # We record the time along with when they consented/refused so we know
  # who hasn't seen the page yet. If electronic_consent is null, they haven't
  # said yes or no yet.
  def record_electronic_consent!(consented)
    update!(electronic_consent: consented, electronic_consent_at: Time.current)
  end

  # A managed entity can't outlive the entity it takes its tax information from,
  # so archiving that entity archives every managed entity linked to it.
  def archive!
    transaction do
      update!(archived_at: Time.current)
      linked_managed_legal_entities.not_archived.find_each(&:archive!)
    end
  end

  def archived?
    archived_at.present?
  end

  def latest_usable_tax_form
    return tax_legal_entity.latest_usable_tax_form if linked_tax_legal_entity?

    @latest_usable_tax_form ||= tax_forms.completed.where(tin_hash:).order(completed_at: :desc, created_at: :desc).first
  end

  delegate :masked_tin, to: :latest_usable_tax_form, allow_nil: true

  def emails
    if managed?
      [payees.first&.email].compact
    else
      users.map(&:email)
    end
  end

  private

  def managing_event_cannot_change
    if managing_event_id_changed?
      errors.add(:managing_event_id, "cannot change once a legal entity is created")
    end
  end

  def tin_hash_cannot_change
    if tin_hash_changed? && tin_hash_was.present?
      errors.add(:tin_hash, "cannot change once set")
    end
  end

  # Like the TIN it copies, the entity a managed entity takes its tax
  # information from is fixed once chosen. A new TIN means a new legal entity
  # (see LegalEntitiesController#replace).
  def tax_legal_entity_cannot_change
    if tax_legal_entity_id_changed? && tax_legal_entity_id_was.present?
      errors.add(:tax_legal_entity, "cannot change once set")
    end
  end

  # Whether a payment needs a tax form depends on the type of the entity it's
  # paid through, so payments that already went out keep the type they were
  # sent under. A managed entity that has to take another type is replaced
  # instead (see MigratesLegalEntityPayees#link_or_replace_managed_legal_entity!).
  def entity_type_cannot_change_after_payments_sent
    if payments.successful_or_sent.exists?
      errors.add(:entity_type, "can't change once payments have gone out under it")
    end
  end

  def tax_legal_entity_constraints
    target = tax_legal_entity

    errors.add(:tax_legal_entity, "can only be linked from a managed legal entity") unless managed?
    errors.add(:tax_legal_entity, "can't be a managed legal entity") if target.managed?
    errors.add(:tax_legal_entity, "must be the same type of legal entity") if entity_type != target.entity_type

    # A managed entity with no TIN yet picks up the linked entity's (now, or once
    # it has one); one with its own TIN can only link to that same TIN.
    if tin_hash.present? && tin_hash != target.tin_hash
      errors.add(:tax_legal_entity, "has a different TIN than this legal entity")
    end

    return unless tax_legal_entity_id_changed?

    errors.add(:tax_legal_entity, "can't be archived") if target.archived?

    if tax_forms.completed.not_discarded.exists?
      errors.add(:tax_legal_entity, "can't be linked to a legal entity that has its own completed tax form")
    end

    # A managed entity is the payee's to link, and only to an entity of theirs.
    # Payees are created after the entity, so this is only checked once one
    # exists. (Not through the association on a new record: that would cache it
    # as empty and hide the payee created right after.)
    payee = Payee.find_by(legal_entity_id: id) if persisted?
    if payee.present? && !target.users.exists?(email: payee.email)
      errors.add(:tax_legal_entity, "must belong to the recipient")
    end
  end

  # Changing the type of an entity that managed entities are linked to would
  # leave them claiming a type their tax information no longer has.
  def entity_type_matches_linked_managed_legal_entities
    if linked_managed_legal_entities.not_archived.where.not(entity_type:).exists?
      errors.add(:entity_type, "must match the managed legal entities linked to this one")
    end
  end

  def tax_address_form
    tax_entity.latest_tax_form
  end

end
