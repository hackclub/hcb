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
#  replaced_by_id        :bigint
#  tax_legal_entity_id   :bigint
#
# Indexes
#
#  index_legal_entities_on_managing_event_id    (managing_event_id)
#  index_legal_entities_on_replaced_by_id       (replaced_by_id)
#  index_legal_entities_on_tax_legal_entity_id  (tax_legal_entity_id)
#  index_legal_entities_on_tin_hash             (tin_hash)
#
# Foreign Keys
#
#  fk_rails_...  (replaced_by_id => legal_entities.id)
#  fk_rails_...  (tax_legal_entity_id => legal_entities.id)
#
# Check Constraints
#
#  legal_entities_replaced_by_not_self                (replaced_by_id IS NULL OR replaced_by_id <> id)
#  legal_entities_tax_legal_entity_not_self           (tax_legal_entity_id IS NULL OR tax_legal_entity_id <> id)
#  legal_entities_tax_legal_entity_only_when_managed  (tax_legal_entity_id IS NULL OR managing_event_id IS NOT NULL)
#
class LegalEntity < ApplicationRecord
  include Hashid::Rails

  include PublicIdentifiable
  set_public_id_prefix :len

  has_paper_trail

  include TaxInformation

  # Some legal entities will be managed by events,
  # if a payment was sent by manually inputting details
  belongs_to :managing_event, class_name: "Event", optional: true

  # A managed legal entity can take its tax information from one of the
  # recipient's own legal entities. See LegalEntity::TaxInformation.
  belongs_to :tax_legal_entity, class_name: "LegalEntity", optional: true, inverse_of: :linked_managed_legal_entities
  has_many :linked_managed_legal_entities, class_name: "LegalEntity", foreign_key: :tax_legal_entity_id, inverse_of: :tax_legal_entity

  # An archived entity points at the one that took over its payees and pending
  # work. See MigratesLegalEntityPayees#replace_managed_legal_entity!.
  belongs_to :replaced_by, class_name: "LegalEntity", optional: true, inverse_of: :replaced_legal_entities
  has_many :replaced_legal_entities, class_name: "LegalEntity", foreign_key: :replaced_by_id, inverse_of: :replaced_by

  enum :entity_type, { person: "person", business: "business", corporation: "corporation" }

  has_many :legal_entity_users
  has_many :users, through: :legal_entity_users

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
  # The types of business an admin can create for a recipient to link to.
  RECIPIENT_BUSINESS_TYPES = %w[business corporation].freeze

  # Whether an unlinked entity's TIN is banned, in SQL: #tin_banned? for a
  # query. Must stay in step with Tax::IdentificationNumber#legal_entities.
  TIN_BANNED_SQL = <<~SQL.squish
    EXISTS (
      SELECT 1 FROM legal_entities banned
      WHERE banned.banned_reason <> '' AND (
        (legal_entities.tin_hash IS NOT NULL AND banned.tin_hash = legal_entities.tin_hash)
        OR (legal_entities.tin_hash IS NULL AND (
          banned.id = legal_entities.id
          OR banned.tax_legal_entity_id = legal_entities.id
          OR (banned.managing_event_id IS NOT NULL AND banned.tax_legal_entity_id IS NULL
              AND banned.replaced_by_id IN (SELECT linked.id FROM legal_entities linked WHERE linked.tax_legal_entity_id = legal_entities.id))
        ))
      )
    )
  SQL
  private_constant :TIN_BANNED_SQL

  # Only for entities that aren't linked: a linked one is banned by its tax entity's TIN.
  scope :tin_banned, -> { where(Arel.sql(TIN_BANNED_SQL)) }
  scope :not_tin_banned, -> { where.not(Arel.sql(TIN_BANNED_SQL)) }

  # Imported managed entities the import couldn't link with certainty, for an
  # admin to link. See Maintenance::ImportPaymentRecipientPayeesTask. Leaves
  # out those that are banned themselves, which can't be linked, and those
  # whose recipient's legal entities are all banned, since there's nothing an
  # admin can link them to.
  scope :needs_tax_link, -> {
    managed.not_archived.where(tax_legal_entity_id: nil).not_tin_banned
           .where(id: Payee.where.not(imported_at: nil).select(:legal_entity_id))
           .where.not(id: with_banned_recipient_payees.select(:legal_entity_id))
  }

  # Payees whose recipient has active legal entities of their own, every one
  # banned: #managed_recipient_banned? for a query. Keep the two in step.
  def self.with_banned_recipient_payees
    recipient_les = not_archived.where(managing_event_id: nil)
                                .where(id: LegalEntityUser.where("legal_entity_users.user_id = users.id").select(:legal_entity_id))

    Payee.joins("JOIN users ON users.email = payees.email")
         .where.not(legal_entity_id: nil)
         .where(recipient_les.arel.exists)
         .where.not(recipient_les.not_tin_banned.arel.exists)
  end

  validate :managing_event_cannot_change, on: :update
  validate :tin_hash_cannot_change, on: :update
  validate :tax_legal_entity_cannot_change, on: :update
  validate :tax_legal_entity_constraints, if: -> { tax_legal_entity_id.present? && (tax_legal_entity_id_changed? || entity_type_changed? || tin_hash_changed?) }
  validate :entity_type_matches_linked_managed_legal_entities, on: :update, if: :entity_type_changed?
  validate :entity_type_cannot_change_after_payments_sent, on: :update, if: :entity_type_changed?

  delegate :address_city, :address_country, :address_line1, :address_postal_code, :address_state, to: :latest_tax_form, allow_nil: true

  after_update do
    if entity_type_previously_changed?
      payments.each(&:update_requires_tax_form)
    end
  end

  # Linked managed entities (and the unlinked ones they replaced) pick up the
  # TIN once it's set, so their payments land on the same 1099.
  after_update if: -> { tin_hash_previously_changed?(from: nil) } do
    linked_managed_legal_entities.where(tin_hash: nil).find_each { |le| le.update!(tin_hash:) }
    replaced_legal_entities.managed.where(tin_hash: nil, tax_legal_entity_id: nil).find_each { |le| le.update!(tin_hash:) }
  end

  def managed?
    managing_event_id.present?
  end

  def needs_tax_legal_entity?
    can_link_tax_legal_entity? && tax_form_required? && !completed_tax_form?
  end

  def can_link_tax_legal_entity?
    managed? && !linked_tax_legal_entity? && !archived?
  end

  # Takes the target's entity type and TIN, and discards any form the payee
  # started on this entity. Lock order (target, self, payees) must match every
  # other path that links or replaces, to avoid deadlocks.
  def link_tax_legal_entity!(target)
    transaction do
      target.lock!
      lock!
      payees.lock.load

      own_tax_forms.where(aasm_state: [:pending, :sent]).find_each(&:mark_discarded!)
      update!(tax_legal_entity: target, entity_type: target.entity_type, tin_hash: tin_hash || target.tin_hash)
    end

    refresh_pending_contractors_payments!
  end

  # Whether two names are the same, ignoring case, spacing and punctuation.
  # Blank names never match.
  def self.names_match?(a, b)
    a, b = [a, b].map { |name| name.to_s.downcase.gsub(/[^[:alnum:][:space:]]/, "").squish }
    a.present? && a == b
  end

  def self.active_owned_by(user)
    return none if user.nil?

    user.legal_entities.not_archived.where(managing_event_id: nil)
  end

  # Older managed entities may have more than one payee: prefer the active one.
  def managed_payee
    return unless managed?

    payees.order(Arel.sql("payees.archived_at DESC NULLS FIRST"), id: :desc).first
  end

  def managed_recipient_email
    managed_payee&.email
  end

  def managed_recipient
    email = managed_recipient_email
    User.find_by(email:) if email.present?
  end

  def managed_recipient_legal_entities
    LegalEntity.active_owned_by(managed_recipient)
  end

  # The recipient's own entities this managed entity may be linked to. Takes
  # them preloaded, to share one load with #managed_recipient_banned?.
  def tax_link_candidates(recipient_les = managed_recipient_legal_entities.to_a)
    recipient_les.reject(&:tin_banned?)
  end

  # Whether the recipient has legal entities of their own and every one is
  # banned. A new business would have no TIN to carry the ban, so none is
  # created for such a recipient. See also .with_banned_recipient_payees.
  def managed_recipient_banned?(recipient_les = managed_recipient_legal_entities.to_a)
    recipient_les.any? && tax_link_candidates(recipient_les).empty?
  end

  # The active entity that ended up replacing this one, following replacements
  # of replacements. Nil if it was never replaced or the chain ends archived.
  def current_replacement
    seen = [id]
    le = replaced_by

    while le&.archived? && le.replaced_by_id.present? && seen.exclude?(le.id)
      seen << le.id
      le = le.replaced_by
    end

    le unless le.nil? || le.archived?
  end

  def default_payout_method_ready?
    default_payout_method&.ready_for_payout? || false
  end

  # Re-check onboarding for any of this entity's contractor positions that are
  # mid-onboarding and payments that are pending. Called when a step that lives
  # on the legal entity (tax form, payout method) completes.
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
      not_archived: !archived? && !tax_entity.archived?,
      form_present: !requires_tax_form || form.present?,
      form_not_mismatched: !requires_tax_form || mismatched_tax_form.nil? && entity_type_mismatched_tax_form.nil?,
      form_verified: !requires_tax_form || form&.tin_verified? || !requires_tax_verification?,
    }.reject { |k, done| done }.keys
  end

  # Its own payments, or those of the managed entities that report under it.
  # One query, so it's cheap enough to call per row.
  def tax_form_required?
    Payee.where(legal_entity_id: id)
         .or(Payee.where(legal_entity_id: linked_managed_legal_entities.not_archived.select(:id)))
         .where(payee_needs_tax_form_sql)
         .exists?
  end

  def tax_form_required_by_own_payments?
    payees.where(payee_needs_tax_form_sql).exists?
  end

  def tin_banned?
    tax_identification_number.banned?
  end

  # Its own ban reason, or that of an entity sharing its TIN.
  def effective_banned_reason
    banned_reason.presence || tax_identification_number.legal_entities.where.not(banned_reason: [nil, ""]).pick(:banned_reason)
  end

  def display_name
    person? ? "Personal" : (name.presence || "Business")
  end

  # Leaves linked managed entities alone; callers replace them instead.
  def archive!
    update!(archived_at: Time.current)
  end

  def archived?
    archived_at.present?
  end

  delegate :masked_tin, to: :latest_usable_tax_form, allow_nil: true

  def emails
    if managed?
      [managed_recipient_email].compact
    else
      users.map(&:email)
    end
  end

  private

  # Whether a payee (correlated on payees.id) has a payment or payroll position
  # still waiting on a tax form.
  def payee_needs_tax_form_sql
    pending_payment = Payment.where("payments.payee_id = payees.id")
                             .where(aasm_state: [:pending_legal_entity, :under_review], requires_tax_form: true)
    onboarding_position = Payroll::Position.onboarding.where("payroll_positions.payee_id = payees.id")

    pending_payment.arel.exists.or(onboarding_position.arel.exists)
  end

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

  def tax_legal_entity_cannot_change
    if tax_legal_entity_id_changed? && tax_legal_entity_id_was.present?
      errors.add(:tax_legal_entity, "cannot change once set")
    end
  end

  # Sent payments keep the type they went out under (it decides requires_tax_form).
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

    if tin_hash.present? && tin_hash != target.tin_hash
      errors.add(:tax_legal_entity, "has a different TIN than this legal entity")
    end

    return unless tax_legal_entity_id_changed?

    errors.add(:tax_legal_entity, "can't be archived") if target.archived?

    # Payees are created after the entity, so skip this until one exists.
    email = managed_recipient_email if persisted?
    if email.present? && !target.users.exists?(email:)
      errors.add(:tax_legal_entity, "must belong to the recipient")
    end
  end

  def entity_type_matches_linked_managed_legal_entities
    if linked_managed_legal_entities.not_archived.where.not(entity_type:).exists?
      errors.add(:entity_type, "must match the managed legal entities linked to this one")
    end
  end

end
