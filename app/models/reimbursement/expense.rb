# frozen_string_literal: true

# == Schema Information
#
# Table name: reimbursement_expenses
#
#  id                        :bigint           not null, primary key
#  aasm_state                :string           not null
#  amount_cents              :integer          default(0), not null
#  approved_at               :datetime
#  deleted_at                :datetime
#  description               :text
#  expense_number            :integer          not null
#  memo                      :text
#  transaction_category_slug :string
#  type                      :string
#  value                     :decimal(, )      default(0.0), not null
#  created_at                :datetime         not null
#  updated_at                :datetime         not null
#  approved_by_id            :bigint
#  reimbursement_report_id   :bigint           not null
#
# Indexes
#
#  index_reimbursement_expenses_on_approved_by_id           (approved_by_id)
#  index_reimbursement_expenses_on_reimbursement_report_id  (reimbursement_report_id)
#  index_reimbursement_expenses_on_updated_at               (updated_at)
#
# Foreign Keys
#
#  fk_rails_...  (approved_by_id => users.id)
#  fk_rails_...  (reimbursement_report_id => reimbursement_reports.id)
#
module Reimbursement
  class Expense < ApplicationRecord
    include ApplicationHelper
    belongs_to :report, inverse_of: :expenses, foreign_key: "reimbursement_report_id", touch: true
    monetize :amount_cents, as: "amount", with_model_currency: :currency
    validates :amount_cents, numericality: { greater_than_or_equal_to: 0 }, integer_column: true
    attribute :expense_number, :integer
    has_one :expense_payout, foreign_key: "reimbursement_expenses_id", inverse_of: :expense
    has_one :event, through: :report
    has_one :user, through: :report
    belongs_to :approved_by, class_name: "User", optional: true
    include AASM
    include Receiptable

    include Hashid::Rails
    hashid_config salt: ""
    def self.inherited(subclass)
      # Force STI subclasses to use the same hashid configuration to ensure no
      # salt is used.
      super
      subclass.instance_variable_set(:@hashid_configuration, hashid_configuration)
    end

    has_paper_trail
    acts_as_paranoid

    scope :mileage, -> { where(type: "Reimbursement::Expense::Mileage") }
    scope :to_sum, -> { where.not(type: Reimbursement::Expense::Fee.name) }

    include PublicIdentifiable
    set_public_id_prefix :rme

    include PublicActivity::Model
    tracked owner: proc{ |controller, record| controller&.current_user }, recipient: proc { |controller, record| record.user }, event_id: proc { |controller, record| record.event&.id }, only: []

    before_validation :set_amount_cents

    validates :expense_number, uniqueness: { scope: :reimbursement_report_id }
    validate :valid_expense_type
    validate :mileage_is_paid_in_usd, if: -> { is_mileage? && (new_record? || type_changed? || reimbursement_report_id_changed?) }

    # The labels of the accounting codes the dropped `category` column held
    # before transaction_category_slug replaced it (#15936), so the report
    # timeline can still show edits to the category made while it was in use.
    # PaperTrail stored the codes themselves, and without the enum its
    # changesets return them as-is.
    LEGACY_CATEGORY_LABELS = {
      7000 => "Advertising / Marketing",
      7031 => "Customs Fees",
      7042 => "Dues & Subscriptions",
      7053 => "Equipment & Furniture",
      8130 => "Food & Entertainment",
      8805 => "Gifts",
      7050 => "Janitorial & Maintenance",
      8120 => "Mileage",
      7044 => "Office Supplies",
      7047 => "Postage & Shipping",
      7030 => "Prizes",
      7034 => "Project Supplies",
      7045 => "Software",
      7041 => "Taxes & Licenses",
      7035 => "Technical Infrastructure",
      8150 => "Training",
      8110 => "Travel"
    }.freeze

    # What the expense's payout is categorized as on the ledger, picked by the
    # reimbursee from the same categories the payment transfer form offers.
    # Fees answer "bank-fees" instead (Reimbursement::Expense::Fee), which is
    # in that list too. Only checked when it's picked: an organization can lose
    # a category (Grants, with card grants) that its expenses are already under.
    validates :transaction_category_slug,
              inclusion: { in: ->(expense) { TransactionCategory::Definition.payment_selectable(expense.report.event).keys } },
              allow_nil: true,
              if: :transaction_category_slug_changed?

    # The reimbursee chose it, like a category picked on the transfer form.
    def transaction_category_assignment_strategy
      "manual"
    end

    before_validation do
      unless self.expense_number
        self.expense_number = (self.report.expenses.with_deleted.pluck(:expense_number).max || 0) + 1
      end
    end

    include TouchHistory

    # A reimbursement's receipts hang off the expense, not off the HCB code its
    # payout creates, so the payout's ledger item can only learn about them from
    # this side. `Receipt` touches its receiptable on create, update and destroy,
    # which is what gets us here.
    after_touch do
      expense_payout&.ledger_item&.refresh!
    end

    broadcasts_refreshes_to ->(expense) { expense.was_touched? ? :_noop : expense.report }

    # The receipts an expense card shows, oldest first, with everything the
    # card reads from them (file, uploader, pairings) loaded up front. The
    # card asks for them several times, and a report shows a card per expense.
    def receipts_for_display
      @receipts_for_display ||= self.class.receipts_for_display_scope.where(receiptable: self).to_a.each do |receipt|
        receipt.association(:receiptable).target = self
      end
    end

    # Loads #receipts_for_display for many expenses in one go, for a report's page.
    def self.preload_receipts_for_display(expenses)
      return expenses if expenses.empty?

      receipts = receipts_for_display_scope.where(receiptable_type: polymorphic_name, receiptable_id: expenses.map(&:id)).group_by(&:receiptable_id)
      expenses.each do |expense|
        loaded = receipts[expense.id] || []
        loaded.each { |receipt| receipt.association(:receiptable).target = expense }
        expense.instance_variable_set(:@receipts_for_display, loaded)
      end
    end

    def self.receipts_for_display_scope
      Receipt.with_attached_file.includes(:user, :suggested_pairings).order(created_at: :asc)
    end

    scope :complete, -> { where.not(memo: nil, amount_cents: 0).merge(self.with_receipt) }

    aasm do
      state :pending, initial: true
      state :approved

      event :mark_approved do
        transitions from: :pending, to: :approved
        after do |current_user|
          if report.team_review_required? && current_user
            update(approved_by: current_user)
            create_activity(key: "reimbursement_expense.approved", owner: current_user)
          end

        end
      end

      event :mark_pending do
        transitions from: :approved, to: :pending
        after do |current_user|
          update(approved_by: current_user) if current_user
        end
      end
    end

    before_update do
      if approved? && (memo_changed? || amount_cents_changed? || transaction_category_slug_changed? || description_changed?)
        mark_pending!
        self.approved_by = nil
      end
    end

    def receipt_required?
      true
    end

    def marked_no_or_lost_receipt_at
      nil
    end

    def missing_receipt?
      # Method needs to be defined for receiptable
      true
    end

    def rejected?
      report.rejected? || pending? && report.closed?
    end

    # multiplier for value -> amount_cents
    def rate
      Money.from_amount(1, currency).cents
    end

    delegate :conversion_rate, to: :report

    def value_label
      label = "Amount"
      label += " (#{currency})" unless currency == "USD"
      label
    end

    def set_amount_cents
      self.amount_cents = (rate * value).round
    end

    # Attaches `file` as this expense's receipt and fills in the memo and amount
    # extracted from it. Extraction runs synchronously for :quick_expense uploads.
    def attach_quick_expense_receipt!(file, uploader:)
      receipt = ::ReceiptService::Create.new(
        receiptable: self,
        uploader:,
        attachments: [file],
        upload_method: :quick_expense
      ).run!.first&.reload # extraction persists to a separate instance, so refresh ours
      return if receipt.nil?

      suggestions = { memo: receipt.suggested_memo.presence }
      # amount_cents is derived from value (see #set_amount_cents). A mileage
      # expense's value is miles, so a receipt total doesn't apply to it.
      if is_standard? && receipt.extracted_total_amount_cents
        suggestions[:value] = receipt.extracted_total_amount_cents.to_d / rate
      end

      update(suggestions.compact)
    end

    def is_standard?
      type.nil? || type == "Reimbursement::Expense"
    end

    def is_mileage?
      type == "Reimbursement::Expense::Mileage"
    end

    def is_fee?
      type == "Reimbursement::Expense::Fee"
    end

    delegate :currency, to: :report

    def missing_category?
      transaction_category_slug.nil?
    end

    def card_label
      return memo + " (#{render_money(amount_cents)})" if memo && !is_standard?

      memo
    end

    delegate :locked?, to: :report

    def status_color
      return "muted" if pending? && report.draft?
      return "primary" if rejected?
      return "warning" if pending? || report.reversed?

      "success"
    end

    def valid_expense_type
      unless type.nil? || [Reimbursement::Expense.name, Reimbursement::Expense::Mileage.name, Reimbursement::Expense::Fee.name].include?(type)
        errors.add(:type, "must be a valid expense type.")
      end
    end

    # The mileage rate is in US cents, so it can't be paid in another currency.
    # This isn't on Expense::Mileage because switching an expense's type
    # validates it as the class it was loaded as.
    def mileage_is_paid_in_usd
      return if report.nil? || currency == "USD"

      errors.add(:type, "can't be mileage because this report is paid in #{currency}, not USD")
    end

    before_validation do
      if self.type.nil?
        self.type = Reimbursement::Expense.name
      end
    end

  end
end
