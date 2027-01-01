# frozen_string_literal: true

# == Schema Information
#
# Table name: increase_checks
#
#  id                      :bigint           not null, primary key
#  aasm_state              :string           not null
#  address_city            :string
#  address_line1           :string
#  address_line2           :string
#  address_state           :string
#  address_zip             :string
#  amount                  :integer
#  approved_at             :datetime
#  canceled_at             :datetime
#  check_number            :string
#  column_delivery_status  :string
#  column_object           :jsonb
#  column_status           :string
#  completed_at            :datetime
#  failed_at               :datetime
#  increase_object         :jsonb
#  increase_status         :string
#  memo                    :string
#  payment_for             :string
#  recipient_company       :string
#  recipient_email         :string
#  recipient_name          :string
#  rejected_at             :datetime
#  returned_at             :datetime
#  send_email_notification :boolean          default(FALSE)
#  sent_at                 :datetime
#  created_at              :datetime         not null
#  updated_at              :datetime         not null
#  canceled_by_id          :bigint
#  column_id               :string
#  event_id                :bigint           not null
#  increase_id             :string
#  ledger_id               :bigint           not null
#  payment_recipient_id    :bigint
#  user_id                 :bigint
#
# Indexes
#
#  index_increase_checks_on_canceled_by_id                  (canceled_by_id)
#  index_increase_checks_on_column_id                       (column_id) UNIQUE
#  index_increase_checks_on_event_id                        (event_id)
#  index_increase_checks_on_event_id_and_created_at_and_id  (event_id,created_at,id)
#  index_increase_checks_on_ledger_id                       (ledger_id)
#  index_increase_checks_on_payment_recipient_id            (payment_recipient_id)
#  index_increase_checks_on_transaction_id                  ((((increase_object -> 'deposit'::text) ->> 'transaction_id'::text)))
#  index_increase_checks_on_updated_at                      (updated_at)
#  index_increase_checks_on_user_id                         (user_id)
#
# Foreign Keys
#
#  fk_rails_...  (canceled_by_id => users.id)
#  fk_rails_...  (event_id => events.id)
#  fk_rails_...  (ledger_id => ledgers.id)
#  fk_rails_...  (user_id => users.id)
#
class IncreaseCheck < ApplicationRecord
  # [@garyhtou] `IncreaseCheck` superseded `Check` starting March 2023.
  # On January 2024, we switched check printing & mailing services from
  # Increase to Column. This model, although still named `IncreaseCheck`, now
  # handles Column check transfers.
  has_paper_trail

  include AASM
  include Payoutable
  include Freezable
  include HasPaymentRecipient

  include PgSearch::Model
  pg_search_scope :search_recipient, against: [:recipient_name, :memo], using: { tsearch: { prefix: true, dictionary: "english" } }, ranked_by: "increase_checks.created_at"

  include PublicActivity::Model
  tracked owner: proc { |controller, record| record.user || controller&.current_user }, event_id: proc { |controller, record| record.event.id }, only: [:create]

  include Hashid::Rails
  hashid_config salt: ""

  include PublicIdentifiable
  set_public_id_prefix :ick

  VALID_DURATION = 180.days
  US_STATES = {
    "Alabama"          => "AL",
    "Alaska"           => "AK",
    "Arizona"          => "AZ",
    "Arkansas"         => "AR",
    "California"       => "CA",
    "Colorado"         => "CO",
    "Connecticut"      => "CT",
    "Delaware"         => "DE",
    "Washington, D.C." => "DC",
    "Florida"          => "FL",
    "Georgia"          => "GA",
    "Hawaii"           => "HI",
    "Idaho"            => "ID",
    "Illinois"         => "IL",
    "Indiana"          => "IN",
    "Iowa"             => "IA",
    "Kansas"           => "KS",
    "Kentucky"         => "KY",
    "Louisiana"        => "LA",
    "Maine"            => "ME",
    "Maryland"         => "MD",
    "Massachusetts"    => "MA",
    "Michigan"         => "MI",
    "Minnesota"        => "MN",
    "Mississippi"      => "MS",
    "Missouri"         => "MO",
    "Montana"          => "MT",
    "Nebraska"         => "NE",
    "Nevada"           => "NV",
    "New Hampshire"    => "NH",
    "New Jersey"       => "NJ",
    "New Mexico"       => "NM",
    "New York"         => "NY",
    "North Carolina"   => "NC",
    "North Dakota"     => "ND",
    "Ohio"             => "OH",
    "Oklahoma"         => "OK",
    "Oregon"           => "OR",
    "Pennsylvania"     => "PA",
    "Rhode Island"     => "RI",
    "South Carolina"   => "SC",
    "South Dakota"     => "SD",
    "Tennessee"        => "TN",
    "Texas"            => "TX",
    "Utah"             => "UT",
    "Vermont"          => "VT",
    "Virginia"         => "VA",
    "Washington"       => "WA",
    "West Virginia"    => "WV",
    "Wisconsin"        => "WI",
    "Wyoming"          => "WY"
  }.freeze

  has_one :ledger_item, class_name: "Ledger::Item", as: :linked_object
  has_many :approval_attempts, as: :transfer, class_name: "Governance::Admin::Transfer::ApprovalAttempt", inverse_of: :transfer
  belongs_to :event
  # The ledger the money leaves. That's always the event's ledger for now, but
  # it won't be once transfers can come from other ledgers.
  belongs_to :ledger
  before_validation :assign_ledger, if: -> { new_record? || will_save_change_to_event_id? }
  belongs_to :user, optional: true
  belongs_to :canceled_by, class_name: "User", optional: true

  def payment_recipient_attributes
    %i[recipient_company address_line1 address_line2 address_city address_state address_zip]
  end

  has_one :canonical_pending_transaction
  has_one :employee_payment, class_name: "Employee::Payment", as: :payout
  has_one :reimbursement_payout_holding, class_name: "Reimbursement::PayoutHolding", inverse_of: :increase_check, required: false
  has_one :payment_attempt, as: :payout, class_name: "Payment::Attempt"
  has_one :payment, through: :payment_attempt

  # Runs on the same save that changes the status, whether that's an admin's
  # review or a Column webhook.
  before_save :stamp_lifecycle_timestamp

  after_create do
    create_canonical_pending_transaction!(event:, amount_cents: -amount, memo: "OUTGOING CHECK", date: created_at)
  end

  after_update if: -> { column_status_previously_changed?(to: "stopped") } do
    canonical_pending_transaction.decline!

    if reimbursement_payout_holding.present?
      reimbursement_payout_holding.mark_failed!
    elsif payment_attempt.present?
      payment_attempt.mark_failed!
    else
      IncreaseCheckMailer.with(check: self).notify_stopped.deliver_later if self.send_email_notification
    end
  end

  after_update if: -> { column_status_previously_changed?(to: "rejected") } do
    canonical_pending_transaction.decline!
    reimbursement_payout_holding.mark_failed! if reimbursement_payout_holding.present?
  end

  after_update if: -> { column_status_previously_changed?(to: "settled") } do
    payment_attempt&.mark_successful!
    create_activity(key: "increase_check.deposited", owner: nil)
  end

  aasm timestamps: true, whiny_persistence: true do
    state :pending, initial: true
    state :approved
    state :rejected

    event :mark_approved do
      after do |approved_by = nil|
        if self.send_email_notification
          IncreaseCheck::RemindUndepositedRecipientJob.set(wait: 30.days).perform_later(self)
          IncreaseCheck::RemindUndepositedRecipientJob.set(wait: (180 - 30).days).perform_later(self)
        end

        canonical_pending_transaction.update(fronted: true)
        create_activity(key: "increase_check.approved", owner: approved_by)
      end
      transitions from: :pending, to: :approved

      after_commit do
        IncreaseCheckMailer.with(check: self).notify_recipient.deliver_later if self.send_email_notification
        employee_payment.mark_paid! if employee_payment.present?
        payment_attempt&.payout_sent!
      end
    end

    event :mark_rejected do
      after do |rejected_by = nil|
        canonical_pending_transaction.decline!
        # An explicit `owner: nil` overrides the `tracked` default (the
        # check's sender), so a rejection with no actor is logged ownerless.
        create_activity(key: "increase_check.rejected", owner: rejected_by)
        employee_payment&.mark_rejected!(send_email: false) # Operations will manually reach out
        payment_attempt.mark_rejected! if payment_attempt&.may_mark_rejected?
      end
      transitions from: :pending, to: :rejected
    end
  end

  validates :amount, numericality: { greater_than: 0, message: "can't be zero!" }
  validates :memo, length: { in: 1..40 }, on: :create
  validates :recipient_name, length: { in: 1..250 }
  validates :recipient_company, length: { maximum: 40 } # Column's limit for `payee_company`
  normalizes :recipient_company, with: ->(recipient_company) { recipient_company.strip.presence }
  validates_presence_of :memo, :payment_for, :recipient_name, :address_line1, :address_city, :address_zip
  validates_presence_of :address_state, message: "Please select a state!"
  validates :address_state, inclusion: { in: US_STATES.values, message: "This isn't a valid US state!", allow_blank: true }
  validates :address_zip, format: { with: /\A\d{5}(?:[-\s]\d{4})?\z/, message: "This isn't a valid ZIP code." }

  validates_email_format_of :recipient_email, allow_nil: true, if: :recipient_email_changed?
  validates_presence_of :recipient_email, on: :create
  normalizes :recipient_email, with: ->(recipient_email) { recipient_email.strip.downcase }

  validate on: :create do
    if amount > event.balance_available_v2_cents
      errors.add(:amount, "You don't have enough money to send this transfer! Your balance is #{ApplicationController.helpers.render_money(event.balance_available_v2_cents)}.")
    end
  end

  validate do
    if (address_line1.to_s.length + address_line2.to_s.length) > 50
      errors.add(:base, "Address line one and line two's combined length can not exceed 50 characters.")
    end
  end

  scope :deposited, -> { where(increase_status: :deposited).or(where(column_status: :settled)) }
  scope :in_transit, -> { where(increase_status: [:pending_submission, :submitting, :submitted, :pending_mailing, :mailed]).or(where(column_status: [:initiated, :issued, :pending_deposit, :pending_first_return, :first_return, :pending_reclear, :pending_second_return, :second_return, :user_initiated_return_submitted, :user_initiated_returned, :user_initiated_return_dishonored, :manual_review])) }
  scope :canceled, -> { where(increase_status: [:rejected, :canceled, :stopped, :returned, :rejected]).or(where(aasm_state: :rejected)).or(where(column_status: [:pending_stop, :stopped, :rejected])) }

  enum :increase_status, {
    pending_approval: "pending_approval",
    pending_submission: "pending_submission",
    submitting: "submitting",
    submitted: "submitted",
    pending_mailing: "pending_mailing",
    mailed: "mailed",
    canceled: "canceled",
    deposited: "deposited",
    stopped: "stopped",
    returned: "returned",
    rejected: "rejected",
    requires_attention: "requires_attention"
  }, prefix: :increase

  # https://column.com/docs/checks/notifications-and-states#states-and-events
  enum :column_status, %w[
    initiated
    issued
    pending_deposit
    settled
    pending_first_return
    first_return
    pending_reclear
    pending_second_return
    second_return
    user_initiated_return_submitted
    user_initiated_returned
    user_initiated_return_dishonored
    pending_stop
    stopped
    manual_review
    rejected
  ].index_with(&:itself), prefix: :column

  enum :column_delivery_status, %w[
    created
    rendered_pdf
    mailed
    in_transit
    in_local_area
    processed_for_delivery
    delivered
    rerouted
    returned_to_sender
    failed
  ].index_with(&:itself), prefix: :column_delivery

  # The timestamp for each status the bank (Column, or Increase before 2024)
  # gives an approved check. Statuses left out, like `initiated`, mean it's
  # still being prepared.
  COLUMN_STATUS_TIMESTAMPS = {
    "issued"                           => :sent_at,
    "manual_review"                    => :sent_at,
    "pending_deposit"                  => :sent_at,
    "pending_first_return"             => :sent_at,
    "first_return"                     => :sent_at,
    "pending_reclear"                  => :sent_at,
    "pending_second_return"            => :sent_at,
    "pending_stop"                     => :sent_at,
    "settled"                          => :completed_at,
    "user_initiated_return_submitted"  => :completed_at,
    "user_initiated_return_dishonored" => :completed_at,
    "stopped"                          => :canceled_at,
    "rejected"                         => :failed_at,
    "second_return"                    => :returned_at,
    "user_initiated_returned"          => :returned_at,
  }.freeze
  INCREASE_STATUS_TIMESTAMPS = {
    "mailed"    => :sent_at,
    "deposited" => :completed_at,
    "canceled"  => :canceled_at,
    "stopped"   => :canceled_at,
    "rejected"  => :failed_at,
    "returned"  => :returned_at,
  }.freeze

  # Which column records when a check reached the stage these statuses put it
  # in, or nil for a stage with no column of its own.
  def self.lifecycle_timestamp(aasm_state:, column_id:, column_status:, increase_status:)
    case aasm_state
    when "rejected" then :rejected_at
    when "approved"
      column_id.present? ? COLUMN_STATUS_TIMESTAMPS[column_status] : INCREASE_STATUS_TIMESTAMPS[increase_status]
    end
  end

  def column?
    column_id.present?
  end

  def increase?
    increase_id.present?
  end

  def state
    if pending?
      :muted
    elsif rejected? || increase_canceled? || increase_stopped? || increase_returned? || increase_rejected? || column_pending_stop? || column_stopped? || column_rejected?
      :error
    elsif increase_deposited? || column_settled?
      :success
    else
      :info
    end
  end

  def state_text
    if column?
      column_status.humanize
    elsif pending?
      "Pending approval"
    elsif rejected?
      "Rejected"
    elsif increase_pending_submission? || increase_submitting? || increase_submitted? || increase_pending_mailing?
      "Processing"
    elsif increase_mailed?
      "On the way"
    elsif increase_deposited?
      "Deposited"
    elsif increase_canceled? || increase_stopped?
      "Canceled"
    elsif increase_returned?
      "Returned"
    else
      "Unknown status"
    end
  end

  alias_attribute :name, :recipient_name

  include HasHcbCode
  has_hcb_code TransactionGroupingEngine::Calculate::HcbCode::INCREASE_CHECK_CODE

  def sent?
    approved?
  end

  def address
    "#{address_line1} #{address_line2} - #{address_city}, #{address_state} #{address_zip}"
  end

  def send_check!(approved_by: User.system_user)
    return unless may_mark_approved?

    send_column!

    mark_approved!(approved_by)
  end

  def can_cancel?
    pending? || (approved? && can_stop?)
  end

  def cancel!(canceled_by = nil)
    if pending?
      transaction do
        mark_rejected!(canceled_by)
        update!(canceled_at: Time.current, canceled_by:)
      end
    elsif approved?
      stop!
    end
  end

  # https://column.com/docs/api/#check-transfer/stop
  def can_stop?
    column_issued? || column_manual_review?
  end

  def stop!
    raise ArgumentError, "Check must have a column id" if column_id.nil?
    raise ArgumentError, "Check must be in issued or manual_review status" if !can_stop?

    column_check = ColumnService.post("/transfers/checks/#{column_id}/stop-payment", idempotency_key: "stop_#{column_id}")

    update!(
      column_object: column_check,
      column_status: column_check["status"],
      column_delivery_status: column_check["delivery_status"],
    )
  end

  private

  LIFECYCLE_ATTRIBUTES = %w[aasm_state column_id column_status increase_status].freeze
  private_constant :LIFECYCLE_ATTRIBUTES

  # Only when the check moves to a new stage, so that saving a check from
  # before these columns existed doesn't record an old status as new. A stage
  # keeps the time it was first reached.
  def stamp_lifecycle_timestamp
    timestamp = self.class.lifecycle_timestamp(**LIFECYCLE_ATTRIBUTES.index_with { |name| self[name] }.symbolize_keys)
    previous = self.class.lifecycle_timestamp(**LIFECYCLE_ATTRIBUTES.index_with { |name| attribute_in_database(name) }.symbolize_keys)
    return if timestamp.nil? || timestamp == previous

    self[timestamp] ||= Time.current
  end

  def assign_ledger
    self.ledger = event&.ledger
  end

  def send_column!(idempotency_key = self.id.to_s)
    account_number_id = (event.column_account_number || event.create_column_account_number)&.column_id

    column_check = ColumnService.post "/transfers/checks/issue",
                                      idempotency_key:,
                                      account_number_id:,
                                      positive_pay_amount: amount,
                                      currency_code: "USD",
                                      payee_name: recipient_name,
                                      mail_check_request: {
                                        message: "Check from #{event.name}",
                                        memo:,
                                        payee_company: recipient_company,
                                        payee_address: {
                                          line_1: address_line1,
                                          line_2: address_line2,
                                          city: address_city,
                                          state: address_state,
                                          postal_code: address_zip,
                                          country_code: "US",
                                        }.compact_blank,
                                        payor_name: event.short_name(length: 40),
                                        payor_address: {
                                          line_1: "8605 Santa Monica Blvd #86294",
                                          city: "West Hollywood",
                                          state: "CA",
                                          postal_code: "90069",
                                          country_code: "US",
                                        },
                                      }.compact

    update!(
      column_id: column_check["id"],
      column_object: column_check,
      check_number: column_check["check_number"],
      column_status: column_check["status"],
      column_delivery_status: column_check["delivery_status"],
    )
  end

end
