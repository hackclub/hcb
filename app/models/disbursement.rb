# frozen_string_literal: true

# == Schema Information
#
# Table name: disbursements
#
#  id                                  :bigint           not null, primary key
#  aasm_state                          :string           not null
#  amount                              :integer
#  deposited_at                        :datetime
#  errored_at                          :datetime
#  in_transit_at                       :datetime
#  name                                :string
#  pending_at                          :datetime
#  rejected_at                         :datetime
#  scheduled_on                        :date
#  should_charge_fee                   :boolean          default(FALSE)
#  transfer_type                       :string           not null
#  created_at                          :datetime         not null
#  updated_at                          :datetime         not null
#  destination_ledger_id               :bigint           not null
#  destination_subledger_id            :bigint
#  destination_transaction_category_id :bigint
#  event_id                            :bigint
#  fulfilled_by_id                     :bigint
#  repayment_split_of_id               :bigint
#  requested_by_id                     :bigint
#  source_event_id                     :bigint
#  source_ledger_id                    :bigint           not null
#  source_subledger_id                 :bigint
#  source_transaction_category_id      :bigint
#
# Indexes
#
#  index_disbursements_on_destination_ledger_id                (destination_ledger_id)
#  index_disbursements_on_destination_subledger_id             (destination_subledger_id)
#  index_disbursements_on_destination_transaction_category_id  (destination_transaction_category_id)
#  index_disbursements_on_event_id                             (event_id)
#  index_disbursements_on_fulfilled_by_id                      (fulfilled_by_id)
#  index_disbursements_on_repayment_split_of_id                (repayment_split_of_id)
#  index_disbursements_on_requested_by_id                      (requested_by_id)
#  index_disbursements_on_source_event_id                      (source_event_id)
#  index_disbursements_on_source_ledger_id                     (source_ledger_id)
#  index_disbursements_on_source_subledger_id                  (source_subledger_id)
#  index_disbursements_on_source_transaction_category_id       (source_transaction_category_id)
#  index_disbursements_on_updated_at                           (updated_at)
#
# Foreign Keys
#
#  fk_rails_...  (destination_ledger_id => ledgers.id)
#  fk_rails_...  (destination_transaction_category_id => transaction_categories.id)
#  fk_rails_...  (event_id => events.id)
#  fk_rails_...  (fulfilled_by_id => users.id)
#  fk_rails_...  (repayment_split_of_id => disbursements.id)
#  fk_rails_...  (requested_by_id => users.id)
#  fk_rails_...  (source_event_id => events.id)
#  fk_rails_...  (source_ledger_id => ledgers.id)
#  fk_rails_...  (source_transaction_category_id => transaction_categories.id)
#
class Disbursement < ApplicationRecord
  include Disbursement::Shared
  include HasHcbCode

  include Freezable
  include Commentable

  validate on: :create do
    if source_event.financially_frozen?
      errors.add(:base, "This transfer can't be created, #{source_event.name} is currently frozen.")
    end
  end

  has_paper_trail

  include Hashid::Rails
  hashid_config salt: ""

  include PublicIdentifiable
  set_public_id_prefix :xfr # Transfer

  # Events only; state-machine config (timestamps, whiny_persistence, states) lives on
  # the first `aasm` block, in Disbursement::Shared. See the note there.
  aasm do
    event :mark_approved do
      after do |fulfilled_by|
        update(fulfilled_by:)
        canonical_pending_transactions.find_each { |cpt| cpt.update(fronted: true) }
      end
      transitions from: [:reviewing, :scheduled], to: :pending
    end

    event :mark_in_transit do
      transitions from: [:pending, :scheduled], to: :in_transit
    end

    event :mark_deposited do
      transitions from: :in_transit, to: :deposited
    end

    event :mark_errored do
      after do
        canonical_pending_transactions.each { |cpt| cpt.decline! }
        repayment&.revert_categories!
      end
      transitions from: [:pending, :in_transit], to: :errored
    end

    event :mark_rejected do
      after do |fulfilled_by|
        update(fulfilled_by:)
        canonical_pending_transactions.each { |cpt| cpt.decline! }
        repayment&.revert_categories!
        create_activity(key: "disbursement.rejected", owner: fulfilled_by)
      end
      transitions from: [:scheduled, :reviewing, :pending], to: :rejected
    end

    event :mark_scheduled do
      after do |fulfilled_by|
        update(fulfilled_by:)
      end
      transitions from: [:pending, :reviewing], to: :scheduled
    end
  end

  belongs_to :event

  has_one :raw_pending_incoming_disbursement_transaction
  has_one :raw_pending_outgoing_disbursement_transaction

  # Incoming/Outgoing are the same row seen through a different lens, so reinterpret
  # the already-loaded record with `becomes` instead of re-SELECTing it. See
  # Disbursement::Shared for what these lenses mean.
  def incoming_disbursement = @incoming_disbursement ||= becomes(Disbursement::Incoming)
  def outgoing_disbursement = @outgoing_disbursement ||= becomes(Disbursement::Outgoing)

  has_many :t_transactions, class_name: "Transaction", inverse_of: :disbursement
  has_many :approval_attempts, as: :transfer, class_name: "Governance::Admin::Transfer::ApprovalAttempt", inverse_of: :transfer
  has_one :repayment, dependent: :destroy, autosave: true, inverse_of: :disbursement
  has_one :repaid_ledger_item, through: :repayment
  # A plain transfer that repaid several expenses is fixed by a reversal and
  # a repayment transfer per expense (see RepaymentService::Split). Each of
  # those points at the transfer they replace.
  belongs_to :repayment_split_of, class_name: "Disbursement", optional: true
  has_many :repayment_split_transfers, class_name: "Disbursement", foreign_key: :repayment_split_of_id, inverse_of: :repayment_split_of

  # What the transfer is for. Decides how each side is categorized.
  enum :transfer_type, { transfer: "transfer", repayment: "repayment", payment: "payment" }, prefix: true, validate: true

  validates_presence_of :source_event_id,
                        :event_id,
                        :amount,
                        :name

  validates :amount, numericality: { greater_than: 0 }
  validate :repayment_matches_amount, if: :transfer_type_repayment?
  # A repayment pays back an expense, so it isn't revenue to charge a fee on.
  validates :should_charge_fee, absence: { message: "can't be charged on a repayment" }, if: :transfer_type_repayment?, on: :create
  validate :events_are_different
  validate :events_are_not_demos, on: :create
  validate :scheduled_on_must_be_in_the_future, on: :create

  # Written alongside the events and subledgers they come from. Reads still go
  # through those until existing rows are backfilled.
  before_validation :assign_ledgers, if: :ledger_sources_changed?

  scope :processing, -> { in_transit }
  scope :scheduled_for_today, -> { scheduled.where(scheduled_on: ..Date.today) }
  scope :not_scheduled, -> { where(scheduled_on: nil) }
  # Rejected and errored transfers never moved money.
  scope :not_failed, -> { where.not(aasm_state: [:rejected, :errored]) }

  SPECIAL_APPEARANCES = {
    hackathon_grant: {
      title: "Hackathon grant",
      memo: "💰 Hackathon grant from Hack Club",
      css_class: "transaction--fancy",
      icon: "purse",
      qualifier: ->(d) { d.source_event_id == EventMappingEngine::EventIds::HACKATHON_GRANT_FUND }
    },
    winter_hardware_wonderland: {
      title: "Winter Hardware Wonderland grant",
      memo: "❄️ Winter Hardware Wonderland Grant",
      css_class: "transaction--icy",
      icon: "freeze",
      qualifier: ->(d) { d.source_event_id == EventMappingEngine::EventIds::WINTER_HARDWARE_WONDERLAND_GRANT_FUND }
    },
    argosy_grant_2024: {
      title: "Grant from the Argosy Foundation",
      memo: "🤖 Argosy Foundation Rookie / Hardship Grant",
      css_class: "transaction--fancy",
      icon: "sam",
      qualifier: ->(d) { d.source_event_id.in?([EventMappingEngine::EventIds::ARGOSY_GRANT_FUND, EventMappingEngine::EventIds::ARGOSY_GRANT_FUND_2025]) && d.created_at > Date.new(2024, 9, 1) }
    },
    first_transparency_grant: {
      title: "FIRST® Transparency grant",
      memo: "🤖 FIRST® Transparency Grant",
      css_class: "transaction--frc",
      icon: "sam",
      qualifier: ->(d) { d.source_event_id == EventMappingEngine::EventIds::FIRST_TRANSPARENCY_GRANT_FUND }
    },
    gene_haas_grant: {
      title: "Grant from Gene Haas",
      memo: "Gene Haas Grant",
      css_class: "transaction--genehaas",
      icon: "sam",
      qualifier: ->(d) { d.source_event_id == EventMappingEngine::EventIds::GENE_HAAS_GRANT_FUND }
    }
  }.freeze

  include PublicActivity::Model
  tracked owner: proc{ |controller, record| controller&.current_user }, recipient: proc { |controller, record| record.destination_event }, event_id: proc { |controller, record| record.source_event.id }, only: [:create]

  # Fronting lets the destination spend a transfer before it settles. Only
  # front transfers into an organization the requester manages, so an
  # unsolicited transfer can't raise its balance before an admin reviews it.
  def self.frontable?(source_event:, destination_event:, requested_by:)
    source_event.plan.front_disbursements_enabled? && OrganizerPosition.role_at_least?(requested_by, destination_event, :manager)
  end

  def approve_by_admin(user)
    # Don't check admin transfer limits for card grants. This method is also
    # used to auto-approve card grants; even ones NOT sent by admins.
    unless source_event == destination_event
      GovernanceService::Admin::Transfer::Approval.new(
        transfer: self,
        amount_cents: amount,
        user:,
      ).ensure_may_approve!
    end

    if scheduled_on.present?
      mark_scheduled!(user)
    else
      mark_approved!(user)
    end
  end

  # Whether this transfer has been reversed and resent as repayments.
  def repayment_split? = repayment_split_transfers.not_failed.exists?

  # This transfer's part in a repayment split: the reversal sends the
  # original back, the repayments and the remainder send it again.
  def repayment_split_role
    return if repayment_split_of_id.nil?
    return :repayment if transfer_type_repayment?

    source_event_id == repayment_split_of.event_id ? :reversal : :remainder
  end

  # The transfers reviewed with this one: the rest of a repayment split, which
  # only adds up to no change in either balance as a whole. Just this one otherwise.
  def review_group
    return Disbursement.where(id:) if repayment_split_of_id.nil?

    group = Disbursement.where(repayment_split_of_id:)
    # shortcut: a transfer split again after its first set was rejected shows both rejected sets as one; give each set its own record if reviewers need them apart.
    rejected? || errored? ? group.where(aasm_state: [:rejected, :errored]) : group.not_failed
  end

  # All or nothing, so a repayment split is never left half approved. Each
  # returns the transfers it moved.
  def approve_group_by_admin(user)
    return [self].each { approve_by_admin(user) } if repayment_split_of_id.nil?

    # A set moves no money on net, so it's checked against the admin's limit
    # once, for the amount it resends. Checked before anything changes, so a
    # denial stays on record.
    GovernanceService::Admin::Transfer::Approval.new(transfer: self, amount_cents: repayment_split_of.amount, user:).ensure_may_approve!
    transition_group { |disbursement| disbursement.mark_approved!(user) }
  end

  def reject_group!(user = nil)
    transition_group { |disbursement| disbursement.mark_rejected!(user) }
  end

  # Marked as sent by hand. One transfer of a set sent without the rest would move a balance.
  def fulfill_group!
    transition_group(&:mark_in_transit!)
  end

  # Eagerly create HcbCode object
  after_create :local_hcb_code

  # this method will be removed from disbursement, and we will have to go through IncomingDisbursement or OutgoingDisbursement
  def local_hcb_code
    @local_hcb_code ||= begin
      # write a new incoming hcb code for now, we will read from it later
      HcbCode.find_or_create_by(hcb_code: incoming_hcb_code)
      HcbCode.find_or_create_by(hcb_code: outgoing_hcb_code)
    end
  end

  # Override Commentable#all_comments to include comments from both sides of the disbursement
  def all_comments
    Comment.where(commentable: [self, outgoing_disbursement.local_hcb_code, incoming_disbursement.local_hcb_code])
  end

  def events
    [source_event, destination_event]
  end

  def canonical_transactions
    @canonical_transactions ||= CanonicalTransaction.where(hcb_code: [outgoing_hcb_code, incoming_hcb_code])
  end

  def canonical_pending_transactions
    @canonical_pending_transactions ||= ::CanonicalPendingTransaction.where(hcb_code: [outgoing_hcb_code, incoming_hcb_code])
  end

  def transactions_helper
    @transactions_helper ||= Disbursement::TransactionsHelper.new(self)
  end

  def v3_api_state
    state_text.underscore
  end

  def v4_api_state
    if reviewing?
      "pending"
    elsif rejected?
      "rejected"
    elsif pending? || in_transit? || deposited?
      "completed"
    else
      aasm.current_state
    end
  end

  def admin_dropdown_description
    "#{ApplicationController.helpers.render_money amount} for #{name} to #{event.name}"
  end

  private

  def transition_group(&block)
    # Outside a transaction of its own, so what an ordinary transfer's callbacks record stays recorded.
    return [self].each(&block) if repayment_split_of_id.nil?

    transaction do
      # One reviewer at a time per split. Read again under the lock: the set
      # may have been rejected, and the transfer split again, since the page loaded.
      repayment_split_of.lock!
      reload
      review_group.order(:id).to_a.each(&block)
    end
  rescue AASM::InvalidTransition
    raise ArgumentError, "Can't update this set together because one of its transfers already changed status. Refresh to check the set."
  end

  def repayment_matches_amount
    unless repayment && repayment.amount_cents == amount
      errors.add(:amount, "must match the repayment amount. Review your selection and try again.")
    end
  end

  def events_are_different
    self.errors.add(:event, "must be different than source event") if event_id == source_event_id && destination_subledger_id == source_subledger_id
  end

  def events_are_not_demos
    self.errors.add(:event, "cannot be a demo event") if event.demo_mode?
    self.errors.add(:source_event, "cannot be a demo event") if source_event.demo_mode?
  end

  def scheduled_on_must_be_in_the_future
    if scheduled_on.present? && scheduled_on.before?(Time.now.end_of_day)
      self.errors.add(:scheduled_on, "must be in the future")
    end
  end

  def ledger_sources_changed?
    new_record? || will_save_change_to_source_event_id? || will_save_change_to_event_id? ||
      will_save_change_to_source_subledger_id? || will_save_change_to_destination_subledger_id?
  end

  def assign_ledgers
    self.source_ledger = ledger_for(source_event, source_subledger)
    self.destination_ledger = ledger_for(destination_event, destination_subledger)
  end

  # A subledger's money lives on its card grant's ledger, not the event's.
  def ledger_for(event, subledger)
    return subledger.card_grant&.ledger if subledger.present?

    event&.ledger
  end

end
