# frozen_string_literal: true

# == Schema Information
#
# Table name: invoices
#
#  id                                                           :bigint           not null, primary key
#  aasm_state                                                   :string           not null
#  amount_due                                                   :bigint
#  amount_paid                                                  :bigint
#  amount_remaining                                             :bigint
#  archived_at                                                  :datetime
#  attempt_count                                                :bigint
#  attempted                                                    :boolean
#  auto_advance                                                 :boolean
#  due_date                                                     :datetime
#  ending_balance                                               :bigint
#  finalized_at                                                 :datetime
#  hosted_invoice_url                                           :text
#  invoice_pdf                                                  :text
#  item_amount                                                  :bigint
#  item_description                                             :text
#  livemode                                                     :boolean
#  manually_marked_as_paid_at                                   :datetime
#  manually_marked_as_paid_reason                               :text
#  memo                                                         :text
#  number                                                       :text
#  payment_method_ach_credit_transfer_account_number_ciphertext :text
#  payment_method_ach_credit_transfer_bank_name                 :text
#  payment_method_ach_credit_transfer_routing_number            :text
#  payment_method_ach_credit_transfer_swift_code                :text
#  payment_method_card_brand                                    :text
#  payment_method_card_checks_address_line1_check               :text
#  payment_method_card_checks_address_postal_code_check         :text
#  payment_method_card_checks_cvc_check                         :text
#  payment_method_card_country                                  :text
#  payment_method_card_exp_month                                :text
#  payment_method_card_exp_year                                 :text
#  payment_method_card_funding                                  :text
#  payment_method_card_last4                                    :text
#  payment_method_type                                          :text
#  payout_creation_balance_available_at                         :datetime
#  payout_creation_balance_net                                  :integer
#  payout_creation_balance_stripe_fee                           :integer
#  payout_creation_queued_at                                    :datetime
#  payout_creation_queued_for                                   :datetime
#  reimbursable                                                 :boolean          default(TRUE)
#  slug                                                         :text
#  starting_balance                                             :bigint
#  statement_descriptor                                         :text
#  status                                                       :text
#  stripe_dispute_status                                        :string
#  subtotal                                                     :bigint
#  tax                                                          :bigint
#  tax_percent                                                  :decimal(, )
#  total                                                        :bigint
#  void_v2_at                                                   :datetime
#  created_at                                                   :datetime         not null
#  updated_at                                                   :datetime         not null
#  archived_by_id                                               :bigint
#  creator_id                                                   :bigint
#  fee_reimbursement_id                                         :bigint
#  item_stripe_id                                               :text
#  manually_marked_as_paid_user_id                              :bigint
#  payout_creation_queued_job_id                                :text
#  payout_id                                                    :bigint
#  sponsor_id                                                   :bigint
#  stripe_charge_id                                             :text
#  stripe_invoice_id                                            :text
#  voided_by_id                                                 :bigint
#
# Indexes
#
#  index_invoices_on_archived_by_id                   (archived_by_id)
#  index_invoices_on_creator_id                       (creator_id)
#  index_invoices_on_fee_reimbursement_id             (fee_reimbursement_id)
#  index_invoices_on_item_stripe_id                   (item_stripe_id) UNIQUE
#  index_invoices_on_manually_marked_as_paid_user_id  (manually_marked_as_paid_user_id)
#  index_invoices_on_payout_creation_queued_job_id    (payout_creation_queued_job_id) UNIQUE
#  index_invoices_on_payout_id                        (payout_id)
#  index_invoices_on_slug                             (slug) UNIQUE
#  index_invoices_on_sponsor_id                       (sponsor_id)
#  index_invoices_on_status                           (status)
#  index_invoices_on_stripe_charge_id                 (stripe_charge_id)
#  index_invoices_on_stripe_invoice_id                (stripe_invoice_id) UNIQUE
#  index_invoices_on_voided_by_id                     (voided_by_id)
#
# Foreign Keys
#
#  fk_rails_...  (archived_by_id => users.id)
#  fk_rails_...  (creator_id => users.id)
#  fk_rails_...  (fee_reimbursement_id => fee_reimbursements.id)
#  fk_rails_...  (manually_marked_as_paid_user_id => users.id)
#  fk_rails_...  (payout_id => invoice_payouts.id)
#  fk_rails_...  (sponsor_id => sponsors.id)
#  fk_rails_...  (voided_by_id => users.id)
#
class Invoice < ApplicationRecord
  MAX_CARD_AMOUNT = 10_000_00 # Maximum amount we allow to be paid via credit card, in cents

  has_paper_trail skip: [:payment_method_ach_credit_transfer_account_number] # ciphertext columns will still be tracked
  has_encrypted :payment_method_ach_credit_transfer_account_number

  include Hashid::Rails
  hashid_config salt: ""

  include PublicIdentifiable
  set_public_id_prefix :inv

  include HasStripeDashboardUrl
  has_stripe_dashboard_url "invoices", :stripe_invoice_id

  include ChargeDisputable

  extend FriendlyId
  include AASM

  include Freezable

  include PublicActivity::Model
  tracked owner: proc{ |controller, record| controller&.current_user }, event_id: proc { |controller, record| record.event.id }, only: [:create]

  include PgSearch::Model
  pg_search_scope :search_description, associated_against: { sponsor: :name }, against: [:item_description, :item_amount], using: { tsearch: { prefix: true, dictionary: "english" } }, ranked_by: "invoices.created_at"

  scope :unarchived, -> { where(archived_at: nil).where.not(aasm_state: "void_v2", manually_marked_as_paid_at: nil) }
  scope :archived, -> { where.not(archived_at: nil).where.not(aasm_state: "void_v2", manually_marked_as_paid_at: nil) }
  scope :missing_fee_reimbursement, -> { where(fee_reimbursement_id: nil) }
  scope :missing_payout, -> { where("payout_id is null and payout_creation_balance_net is not null") } # some invoices are missing a payout but it is ok because they were paid by check. that is why we additionally check on payout_creation_balance_net
  scope :unpaid, -> { where("aasm_state != 'paid_v2'").where("aasm_state != 'void_v2'") }
  scope :past_due, -> { where("due_date < ?", Time.current) }
  scope :voided, -> { where(aasm_state: "void_v2") }
  scope :not_manually_marked_as_paid, -> { where(manually_marked_as_paid_at: nil) }
  scope :missing_raw_pending_invoice_transaction, -> { joins("LEFT JOIN raw_pending_invoice_transactions ON raw_pending_invoice_transactions.invoice_transaction_id = invoices.id::text").where(raw_pending_invoice_transactions: { id: nil }) }

  friendly_id :slug_text, use: :slugged

  has_one :ledger_item, class_name: "Ledger::Item", as: :linked_object
  belongs_to :sponsor
  accepts_nested_attributes_for :sponsor
  has_one :event, through: :sponsor

  belongs_to :creator, class_name: "User"
  belongs_to :manually_marked_as_paid_user, class_name: "User", optional: true
  belongs_to :payout, class_name: "InvoicePayout", optional: true
  belongs_to :fee_reimbursement, optional: true
  belongs_to :archived_by, class_name: "User", optional: true
  belongs_to :voided_by, class_name: "User", optional: true

  has_one :personal_transaction, required: false
  has_one_attached :manually_marked_as_paid_attachment
  validates :manually_marked_as_paid_attachment, size: { less_than_or_equal_to: 20.megabytes }, if: -> { attachment_changes["manually_marked_as_paid_attachment"].present? }

  aasm timestamps: true do
    state :open_v2, initial: true
    state :paid_v2
    state :deposited_v2
    state :void_v2
    state :refunded_v2

    event :mark_paid do
      transitions from: :open_v2, to: :paid_v2
      after do
        create_activity(key: "invoice.paid", owner: nil)
      end
    end

    event :mark_deposited do
      transitions from: :paid_v2, to: :deposited_v2
    end

    event :mark_void do
      after_commit :refresh_ledger_item
      transitions from: :open_v2, to: :void_v2
      # Manually marking an invoice as paid voids it on Stripe too
      # (see InvoicesController#manually_mark_as_paid), which logs
      # `invoice.manually_marked_paid` instead, so it passes `false` here.
      after do |log_activity = true|
        create_activity(key: "invoice.void", owner: voided_by) if log_activity
      end
    end

    event :mark_refunded do
      transitions from: :paid_v2, to: :refunded_v2
      # `refunded_by` and `amount_cents` are nil when the refund came from
      # Stripe's `charge.refunded` webhook (e.g. a refund made in the Stripe
      # dashboard) rather than InvoiceService::Refund.
      after do |refunded_by = nil, amount_cents = nil|
        create_activity(key: "invoice.refunded", owner: refunded_by, parameters: { amount_cents: }.compact)
      end
    end
  end

  enum :status, {
    draft: "draft", # no invoices use this status anymore
    open: "open",
    paid: "paid",
    void: "void"
  }

  validates_presence_of :item_description, :item_amount, :due_date

  validate :due_date_cannot_be_in_past, on: :create

  validates :item_amount, numericality: { greater_than_or_equal_to: 100, message: "must be at least $1" }

  before_create :set_defaults

  # An invoice doesn't create a canonical (pending) transaction until it's paid,
  # so eagerly create its ledger item on creation. It starts "intended" (no CTs or
  # CPTs) and is filled in when the invoice is paid and its CPT maps back to it.
  after_create_commit unless: -> { ledger_item.present? } do
    safely do
      # amount_cents stays 0 — it's the balance-impacting amount, which is only
      # realized once the invoice is paid and a CPT maps back to this item.
      # memo/status are recomputed by Ledger::Item#refresh! on create; intended_at
      # preserves the creation time through refresh! (see #calculate_intended_at).
      create_ledger_item!(amount_cents: 0, datetime: created_at, intended_at: created_at, memo: smart_memo, short_code: local_hcb_code.short_code, hcb_code: local_hcb_code)
    end
  end

  # Declared after the ledger item callback: after_commit callbacks run in
  # definition order, and the notification email links to the ledger item, so
  # it has to exist before the mail job is enqueued.
  after_create_commit -> {
    unless Authz.for(creator).allowed_to?(:send_without_notifying_managers?, self)
      InvoiceMailer.with(invoice: self).notify_organizers_sent.deliver_later
    end
  }

  # Stripe syncing…
  before_destroy :close_stripe_invoice

  def manually_marked_as_paid?
    manually_marked_as_paid_at.present?
  end

  def payout_transaction
    self.payout&.t_transaction
  end

  def completed_deprecated?
    (payout_transaction && !self.fee_reimbursement) || (payout_transaction && self.fee_reimbursement&.t_transaction) || manually_marked_as_paid?
  end

  def archived?
    archived_at.present?
  end

  def deposited? # TODO move to aasm
    canonical_transactions.count >= 2 || manually_marked_as_paid? || completed_deprecated?
  end

  def state
    return :warning if dispute_open?
    return :error if dispute_lost?
    return :success if paid_v2?
    return :success if manually_marked_as_paid?
    return :error if void_v2?
    return :info if refunded_v2?
    return :muted if archived?
    return :error if due_date < Time.current
    return :warning if due_date < 3.days.from_now

    :muted
  end

  def state_text
    return "Disputed" if dispute_open?
    return "Dispute lost" if dispute_lost?
    return "Deposited" if paid_v2?
    return "Paid" if manually_marked_as_paid?
    return "Voided" if void_v2?
    return "Refunded" if refunded_v2?
    return "Archived" if archived?
    return "Overdue" if due_date < Time.current
    return "Due soon" if due_date < 3.days.from_now

    "Sent"
  end

  def state_icon
    return if dispute_open? || dispute_lost?
    return "checkmark" if deposited? || paid_v2?
  end

  def set_fields_from_stripe_invoice(inv = remote_invoice)
    self.amount_due = inv.amount_due
    self.amount_paid = inv.amount_paid
    self.amount_remaining = inv.amount_remaining
    self.attempt_count = inv.attempt_count
    self.attempted = inv.attempted
    self.auto_advance = inv.auto_advance
    self.due_date = Time.at(inv.due_date).to_datetime # convert from unixtime
    self.ending_balance = inv.ending_balance

    finalized_value = if inv.respond_to?(:status_transitions)
                        inv.status_transitions.finalized_at
                      else
                        inv.try(:finalized_at)
                      end
    self.finalized_at = finalized_value ? Time.at(finalized_value.to_i).to_datetime : nil

    self.hosted_invoice_url = inv.hosted_invoice_url
    self.invoice_pdf = inv.invoice_pdf
    self.livemode = inv.livemode
    self.memo = inv.description
    self.number = inv.number
    self.starting_balance = inv.starting_balance
    self.statement_descriptor = inv.statement_descriptor
    self.status = inv.status
    self.subtotal = inv.subtotal
    self.tax = inv.tax
    # self.tax_percent = inv.tax_percent
    self.total = inv.total

    charge = inv&.charge
    # the charge is unexpanded (just an ID) on responses that weren't fetched
    # through `Partners::Stripe::Invoices::Show`, ex. the response to voiding.
    if charge.is_a?(String)
      self.stripe_charge_id = charge
      return
    end

    self.stripe_charge_id = charge&.id
    # https://stripe.com/docs/api/charges/object#charge_object-payment_method_details
    self.payment_method_type = type = charge&.payment_method_details&.type
    return unless type

    details = charge.payment_method_details[type]
    return unless details

    case type
    when "card"
      self.payment_method_card_brand = details.brand
      self.payment_method_card_checks_address_line1_check = details.checks.address_line1_check
      self.payment_method_card_checks_address_postal_code_check = details.checks.address_postal_code_check
      self.payment_method_card_checks_cvc_check = details.checks.cvc_check
      self.payment_method_card_country = details.country
      self.payment_method_card_exp_month = details.exp_month
      self.payment_method_card_exp_year = details.exp_year
      self.payment_method_card_funding = details.funding
      self.payment_method_card_last4 = details.last4
    when "ach_credit_transfer"
      self.payment_method_ach_credit_transfer_bank_name = details.bank_name
      self.payment_method_ach_credit_transfer_routing_number = details.routing_number
      self.payment_method_ach_credit_transfer_account_number = details.account_number
      self.payment_method_ach_credit_transfer_swift_code = details.swift_code
    end
  end

  def arrival_date
    arrival = self.payout&.arrival_date || 3.business_days.after(payout_creation_queued_for)

    # Add 1 day to account for plaid and Bank processing time
    arrival + 1.day
  end

  def arriving_late?
    DateTime.now > self.arrival_date
  end

  def stripe_obj
    @stripe_obj ||= StripeService::Invoice.retrieve(stripe_invoice_id).to_hash
  end

  def remote_invoice
    @remote_invoice ||= ::Partners::Stripe::Invoices::Show.new(id: stripe_invoice_id).run
  end

  def paid_at
    timestamp = remote_invoice&.status_transitions&.paid_at
    timestamp ? Time.at(timestamp, in: "UTC") : nil
  end

  def remote_status
    remote_invoice.status
  end

  def remote_paid?
    remote_status == "paid"
  end

  def canonical_pending_transaction
    canonical_pending_transactions.first
  end

  def smart_memo
    sponsor.name
  end

  include HasHcbCode
  has_hcb_code TransactionGroupingEngine::Calculate::HcbCode::INVOICE_CODE

  def canonical_pending_transactions
    # A relation (not `[]`) so callers can `find_each` over it, e.g. when refunding.
    return ::CanonicalPendingTransaction.none unless raw_pending_invoice_transaction

    @canonical_pending_transactions ||= ::CanonicalPendingTransaction.where(raw_pending_invoice_transaction_id: raw_pending_invoice_transaction)
  end

  def sync_remote!
    set_fields_from_stripe_invoice
    save!
  end

  def close_stripe_invoice
    # Stripe rejects voiding an invoice that's already void, which would leave
    # invoices voided remotely but not locally stuck that way forever.
    remote_invoice.void_invoice unless remote_invoice.status == "void"
    # `void_invoice` updates `remote_invoice` in place with an unexpanded
    # response; drop it so the sync refetches the expanded invoice.
    @remote_invoice = nil

    sync_remote!
  end

  private

  # An unpaid invoice's ledger item has no transactions, so it takes its status
  # from the invoice and nothing else refreshes it when the invoice is voided.
  def refresh_ledger_item
    safely { reload_ledger_item&.refresh! }
  end

  def raw_pending_invoice_transaction
    raw_pending_invoice_transactions.first
  end

  def raw_pending_invoice_transactions
    @raw_pending_invoice_transactions ||= ::RawPendingInvoiceTransaction.where(invoice_transaction_id: id)
  end

  def set_defaults
    event = sponsor.event.name
    self.memo = "To support #{event}. #{event} is fiscally sponsored by The Hack Foundation (d.b.a. Hack Club), a 501(c)(3) nonprofit with the EIN 81-2908499."

    self.auto_advance = true
  end

  def due_date_cannot_be_in_past
    if due_date.present? && due_date < Time.current
      errors.add(:due_date, "can't be in the past")
    end
  end

  def slug_text
    "#{self.sponsor.name} #{self.item_description}"
  end

end
