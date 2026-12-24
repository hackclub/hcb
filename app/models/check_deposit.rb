# frozen_string_literal: true

# == Schema Information
#
# Table name: check_deposits
#
#  id               :bigint           not null, primary key
#  amount_cents     :integer
#  increase_status  :string
#  rejection_reason :string
#  created_at       :datetime         not null
#  updated_at       :datetime         not null
#  back_file_id     :string
#  column_id        :string
#  created_by_id    :bigint           not null
#  event_id         :bigint           not null
#  front_file_id    :string
#  increase_id      :string
#
# Indexes
#
#  index_check_deposits_on_column_id      (column_id) UNIQUE
#  index_check_deposits_on_created_by_id  (created_by_id)
#  index_check_deposits_on_event_id       (event_id)
#  index_check_deposits_on_increase_id    (increase_id) UNIQUE
#
# Foreign Keys
#
#  fk_rails_...  (event_id => events.id)
#
class CheckDeposit < ApplicationRecord
  include Freezable
  has_paper_trail

  include Hashid::Rails
  hashid_config salt: ""

  include PublicIdentifiable
  set_public_id_prefix :cdp

  REJECTION_DESCRIPTIONS = {
    "incomplete_image"                => "This check was rejected because the photo was incomplete.",
    "duplicate"                       => "This check was rejected as a duplicate.",
    "poor_image_quality"              => "This check was rejected due to poor image quality.",
    "incorrect_amount"                => "This check was rejected because the amount was incorrect.",
    "incorrect_recipient"             => "This check was rejected because the recipient was incorrect.",
    "not_eligible_for_mobile_deposit" => "This check is not eligible for mobile deposit.",
  }.freeze

  monetize :amount_cents

  has_one :ledger_item, class_name: "Ledger::Item", as: :linked_object
  belongs_to :event
  belongs_to :created_by, class_name: "User"
  has_one :canonical_pending_transaction

  after_create_commit :submit!

  after_update if: -> { increase_status_previously_changed?(to: "rejected") } do
    canonical_pending_transaction.decline!
    CheckDepositMailer.with(check_deposit: self).rejected.deliver_later
  end

  after_update if: -> { increase_status_previously_changed?(to: "deposited") } do
    canonical_pending_transaction.update(fronted: true)
    CheckDepositMailer.with(check_deposit: self).deposited.deliver_later
  end

  after_update if: -> { increase_status_previously_changed?(to: "returned") } do
    canonical_pending_transaction.decline!
    local_hcb_code.canonical_transactions.each do |ct|
      fee = ct.fee
      fee.amount_cents_as_decimal = 0
      fee.reason = :transfer_returned
      fee.save!
    end
    CheckDepositMailer.with(check_deposit: self).returned.deliver_later
  end

  has_one_attached :front
  has_one_attached :back
  validates :front, size: { less_than_or_equal_to: 20.megabytes }, if: -> { attachment_changes["front"].present? }
  validates :back, size: { less_than_or_equal_to: 20.megabytes }, if: -> { attachment_changes["back"].present? }

  validates :amount_cents, numericality: { greater_than: 0, message: "can't be zero!" }, presence: true, integer_column: true
  validates :front, attached: true, content_type: [:png, :jpeg], on: :create
  validates :back, attached: true, content_type: [:png, :jpeg], on: :create
  validates_uniqueness_of :column_id, allow_nil: true

  scope :unprocessed, -> { where(increase_id: nil, column_id: nil) }

  enum :increase_status, {
    pending: "pending", # when check deposit created
    submitted: "submitted", # when ProcessColumnCheckDepositJob runs successfully
    manual_submission_required: "manual_submission_required", # when ProcessColumnCheckDepositJob fails
    rejected: "rejected", # if an admin can't manually submit it.
    returned: "returned",
    deposited: "deposited"
  }, default: :pending

  alias_attribute :status, :increase_status

  # Column statuses that move a deposit into one of ours. Column's own
  # `deposited` only means the check was sent to the Fed; the money is in our
  # account once it's `settled`. Every other status (initiated, manual_review,
  # pending_deposit, deposited, pending_reclear, recleared) is still in flight,
  # which `submitted` already covers.
  # https://docs.column.com/checks/notifications-and-states
  COLUMN_STATUSES = {
    "settled"  => "deposited",
    "returned" => "returned",
    "rejected" => "rejected",
  }.freeze

  enum :rejection_reason, {
    incomplete_image: "incomplete_image",
    duplicate: "duplicate",
    poor_image_quality: "poor_image_quality",
    incorrect_amount: "incorrect_amount",
    incorrect_recipient: "incorrect_recipient",
    not_eligible_for_mobile_deposit: "not_eligible_for_mobile_deposit",
    unknown: "unknown"
  }, prefix: :rejection_reason

  include PublicActivity::Model
  tracked owner: proc{ |controller, record| controller&.current_user }, event_id: proc { |controller, record| record.event.id }, only: [:create]

  def submit!
    ProcessColumnCheckDepositJob.perform_later(check_deposit: self)

    create_canonical_pending_transaction!(event:, amount_cents:, memo: "CHECK DEPOSIT", date: created_at)
  end

  def sync_from_column!
    raise ArgumentError, "Check deposit must have a column id" if column_id.blank?

    update_from_column_status!(ColumnService.get("/transfers/checks/#{column_id}")["status"])
  end

  def update_from_column_status!(column_status)
    status = COLUMN_STATUSES[column_status]
    return if status.nil? || status == self.status

    self.status = status
    # Column doesn't tell us why it rejected a check.
    self.rejection_reason = :unknown if rejected?
    save!
  end

  include HasHcbCode
  has_hcb_code TransactionGroupingEngine::Calculate::HcbCode::CHECK_DEPOSIT_CODE

  def state
    return :error if rejected? || returned?
    return :muted if column_id.nil? && increase_id.nil?
    return :success if ledger_item ? ledger_item.ct_count.to_i > 0 : local_hcb_code.ct.present?

    if pending? || manual_submission_required?
      :info
    elsif deposited?
      :success
    elsif submitted?
      :info
    end
  end

  def state_text
    if pending? || manual_submission_required?
      "Processing"
    elsif rejected?
      "Rejected"
    elsif returned?
      "Returned"
    elsif deposited? || (ledger_item ? ledger_item.ct_count.to_i > 0 : local_hcb_code.ct.present?)
      "Deposited"
    elsif submitted?
      "Submitted"
    end
  end

  def rejection_description
    REJECTION_DESCRIPTIONS[rejection_reason] || "This check deposit was rejected."
  end

  def self.rejection_descriptions
    REJECTION_DESCRIPTIONS
  end

  def submitted_to_column_at
    return unless column_id.present?

    @submitted_to_column_at ||= versions.where_object_changes_from(column_id: nil).first&.created_at
  end

  def estimated_arrival_date
    # [@garyhtou] As of 2024-10-22, it takes a median of 7.07 days for a check
    # to deposit from the time it's submitted to Column to when the canonical
    # transaction is created.
    # Average 6.8 days. Min 4.5 days. Max 10.4 days.

    estimated = submitted_to_column_at&.+(1.week)&.to_date
    return nil if estimated.nil?

    estimated
  end

end
