# frozen_string_literal: true

# == Schema Information
#
# Table name: ledger_items
#
#  id                           :bigint           not null, primary key
#  amount_cents                 :integer          not null
#  category                     :string
#  category_assignment_strategy :string           default("automatic"), not null
#  comment_count                :integer          default(0), not null
#  cpt_count                    :integer          default(0), not null
#  ct_count                     :integer          default(0), not null
#  custom_memo                  :text
#  datetime                     :datetime         not null
#  intended_at                  :datetime
#  marked_no_or_lost_receipt_at :datetime
#  memo                         :text             not null
#  not_admin_only_comment_count :integer          default(0), not null
#  pending_at                   :datetime
#  receipt_count                :integer          default(0), not null
#  receipt_due_at               :datetime
#  receipt_required             :boolean
#  settled_at                   :datetime
#  short_code                   :text
#  special_appearance           :string
#  status                       :string           default("pending"), not null
#  system_memo                  :text
#  created_at                   :datetime         not null
#  updated_at                   :datetime         not null
#  author_id                    :bigint
#  linked_object_id             :bigint
#  linked_object_type           :string
#
# Indexes
#
#  index_ledger_items_on_amount_cents         (amount_cents)
#  index_ledger_items_on_author_id            (author_id)
#  index_ledger_items_on_datetime             (datetime)
#  index_ledger_items_on_linked_object        (linked_object_type,linked_object_id)
#  index_ledger_items_on_open_receipt_due_at  (receipt_due_at) WHERE ((receipt_due_at IS NOT NULL) AND receipt_required AND (receipt_count = 0) AND (marked_no_or_lost_receipt_at IS NULL))
#  index_ledger_items_on_receipt_missing      (id) WHERE (receipt_required AND (marked_no_or_lost_receipt_at IS NULL) AND (receipt_count = 0))
#  index_ledger_items_on_short_code           (short_code) UNIQUE
#  index_ledger_items_on_status               (status)
#
# Foreign Keys
#
#  fk_rails_...  (author_id => users.id)
#
class Ledger
  class Item < ApplicationRecord
    self.table_name = "ledger_items"

    include PgSearch::Model
    pg_search_scope :search_memo, against: [:memo], ranked_by: "ledger_items.datetime"

    include Hashid::Rails
    include PublicIdentifiable
    set_public_id_prefix :lit

    has_paper_trail

    include Commentable
    include Commenting
    include Receiptable
    # Card-locking scopes, columns, and the materializer. See the concern.
    include CardLocking::ChargeBehavior

    has_one :hcb_code, class_name: "HcbCode", required: false, foreign_key: "ledger_item_id", inverse_of: :ledger_item
    has_one :personal_transaction, required: false, foreign_key: "ledger_item_id", inverse_of: :ledger_item
    has_many :admin_ledger_audit_tasks, class_name: "Admin::LedgerAudit::Task", foreign_key: "ledger_item_id", inverse_of: :ledger_item
    belongs_to :linked_object, polymorphic: true, optional: true, inverse_of: :ledger_item
    belongs_to :author, class_name: "User", optional: true

    # Every model that declares `has_one :ledger_item, as: :linked_object`.
    # Raw bank transactions have no linked object, so nil is allowed.
    LINKED_OBJECT_TYPES = %w[
      AchTransfer
      BankFee
      CardCharge
      Check
      CheckDeposit
      Disbursement::Incoming
      Disbursement::Outgoing
      Donation
      FeeReimbursementGroup
      FeeRevenue
      IncreaseCheck
      Invoice
      PaypalTransfer
      Reimbursement::ExpensePayout
      Reimbursement::PayoutHolding
      StripeServiceFee
      Wire
      WiseTransfer
    ].freeze

    has_many :ledger_item_tags, class_name: "Ledger::Item::Tag", foreign_key: :ledger_item_id, inverse_of: :ledger_item, dependent: :destroy
    has_many :tags, through: :ledger_item_tags, source: :tag

    has_many :ledger_mappings, class_name: "Ledger::Mapping", foreign_key: :ledger_item_id, inverse_of: :ledger_item
    has_one :primary_mapping, -> { where(on_primary_ledger: true) }, class_name: "Ledger::Mapping", foreign_key: :ledger_item_id, inverse_of: :ledger_item
    has_one :primary_ledger, through: :primary_mapping, source: :ledger, class_name: "::Ledger"

    has_many :canonical_transactions, foreign_key: "ledger_item_id", inverse_of: :ledger_item
    has_many :canonical_pending_transactions, foreign_key: "ledger_item_id", inverse_of: :ledger_item
    # Receipt bin suggestions for this item. The database drops them with it.
    has_many :suggested_pairings, foreign_key: "ledger_item_id", inverse_of: :ledger_item
    has_many :all_ledgers, through: :ledger_mappings, source: :ledger, class_name: "::Ledger"
    has_many :repayments, foreign_key: :ledger_item_id, inverse_of: :repaid_ledger_item
    has_many :repayment_disbursements, through: :repayments, source: :disbursement
    has_one :repaying_repayment, class_name: "Repayment", foreign_key: :repaying_ledger_item_id, inverse_of: :repaying_ledger_item

    enum :status, {
      intended: "intended", # no CTs or CPTs, but has a linked object (e.g. an unpaid invoice); the linked object protects it from pruning
      pending: "pending", # any CPTs contributing to balance
      settled: "settled", # no CPTs contributing to balance or fronted incoming CPT with no CTs
      reversed: "reversed", # sum of CTs is zero
      released: "released", # uncaptured by Stripe (CardCharge only)
      rejected: "rejected", # transfer rejected by ops
      failed: "failed", # error
      canceled: "canceled", # user canceled transfer (for IncreaseCheck this also includes transfers rejected by ops)
      declined: "declined" # CPT has CPDM, no CPTs
    }

    attribute :special_appearance, Ledger::Item::SpecialAppearance::Type.new

    # Transaction categories by slug (db/data/transaction_categories.json). The
    # slug is both the enum label and the stored value, so `category` reads and
    # filters as the same string the rest of HCB uses for a category: in URLs,
    # the API and TransactionCategory::Definition::ALL. Rails also defines
    # method-friendly predicates and scopes for each: `category_food_fun?`,
    # `Ledger::Item.category_food_fun`.
    CATEGORIES = TransactionCategory::Definition::ALL.keys.index_by(&:itself).freeze

    enum :category, CATEGORIES, prefix: :category, validate: { allow_nil: true }

    # Whether someone chose the category (manual) or HCB assigned it
    # (automatic). A manual choice is never overwritten by an automatic one,
    # and that includes choosing no category: nil with "manual" is someone's
    # "None", nil with "automatic" is simply not categorized yet.
    #
    # "None" can't be stored until categories are written to the item directly.
    # For now, clearing a transaction's category destroys its mapping
    # (TransactionCategoryService#set!), so the item goes back to automatic:
    # uncategorized, or its pending transaction's category if only the settled
    # one's was cleared. HCB can then categorize it again.
    enum :category_assignment_strategy, { automatic: "automatic", manual: "manual" }, prefix: :category, default: :automatic, validate: true

    validates_presence_of :amount_cents, :memo, :datetime, :status
    validates :linked_object_type, inclusion: { in: LINKED_OBJECT_TYPES }, allow_nil: true

    normalizes :memo, with: ->(memo) { memo.strip.presence }
    normalizes :system_memo, with: ->(system_memo) { system_memo.strip.presence }
    normalizes :custom_memo, with: ->(custom_memo) { custom_memo.strip.presence }

    monetize :amount_cents

    after_create_commit :assign_linked_object!

    # Set when creating an item whose creator maps it itself once it has
    # given the item its transactions, so it isn't mapped while still empty.
    attr_accessor :skip_map_on_create

    # map! calls refresh!
    after_create :map!, unless: :skip_map_on_create
    after_touch :map!

    # The first transaction landing on a new item isn't a change worth an email.
    after_update :notify_card_charge_amount_changed, if: -> { linked_object_type == "CardCharge" && saved_change_to_amount_cents? && !amount_cents_before_last_save.zero? }

    scope :missing_receipt, -> { where(receipt_required: true, marked_no_or_lost_receipt_at: nil, receipt_count: 0) }
    scope :unmapped, -> { where.missing(:primary_mapping) }

    # How much of this expense live repayments haven't covered yet. Read fresh
    # each time, since it's checked right after locking the item.
    def unrepaid_cents
      Repayment.unrepaid_cents_by_item([self]).fetch(id)
    end

    def status_text
      status.humanize
    end

    def status_css
      case status.to_sym
      when :pending
        "bg-transparent border border-dashed border-muted m0"
      when :settled
        nil
      when :intended
        "bg-transparent border border-dashed border-muted m0"
      when :reversed
        "bg-info m0"
      when :released
        "bg-info m0"
      when :rejected
        "badge m-0 pr-[6px] bg-error"
      when :failed
        "badge m-0 pr-[6px] bg-error"
      when :canceled
        "badge m-0 pr-[6px] bg-error"
      when :declined
        "badge m-0 pr-[6px] bg-error"
      end
    end

    # Substring identifiers (case-insensitive) in the memo that indicate an
    # account-verification micro-deposit. Most use "ACCTVERIFY"; a few companies
    # use other variants. Mirrors CanonicalTransaction#likely_account_verification_related?.
    ACCOUNT_VERIFICATION_MEMO_MATCHES = %w[acctverify verify validation sdv-vrfy amts:].freeze

    # SQL counterpart of #likely_account_verification_related?
    scope :not_likely_account_verification_related, -> {
      where.not("ABS(ledger_items.amount_cents) < 100 AND ledger_items.linked_object_type IS NULL AND ledger_items.memo ILIKE ANY (ARRAY[?])",
                ACCOUNT_VERIFICATION_MEMO_MATCHES.map { |s| "%#{sanitize_sql_like(s)}%" })
    }

    # Account-verification micro-deposit amounts prove ownership of a linked
    # external account, so they're redacted from non-organizer (transparency)
    # viewers, matching the legacy transactions page. These arrive as raw bank
    # transactions (no linked object) — the Ledger-native equivalent of the
    # legacy HCB-000- code, avoiding a dependency on the old transaction engine.
    def likely_account_verification_related?
      return false unless amount_cents.abs < 100
      return false unless linked_object_type.nil?

      ACCOUNT_VERIFICATION_MEMO_MATCHES.any? { |s| memo.downcase.include?(s) }
    end

    # This is defined because the Receiptable concern overrides the receipt_required? method defined by ActiveRecord
    def receipt_required?
      self[:receipt_required]
    end

    def receipt_optional?
      !receipt_required?
    end

    # The cached count, not the association: a lost receipt statement is in
    # `receipts` but doesn't count (see #calculate_receipt_count).
    def without_receipt?
      receipt_count == 0
    end

    # This is defined to take advantage of this model caching receipt count which the Receiptable concern does not implement
    def missing_receipt?
      receipt_required? && marked_no_or_lost_receipt_at.nil? && receipt_count == 0
    end

    def accepts_receipts?
      linked_object_type != "Reimbursement::ExpensePayout"
    end

    # A reimbursement payout's receipts are uploaded to the expense it pays out,
    # not to the payout itself, so read them from there (as HcbCode#receipts
    # does for the payout's HCB code). Every other item reads its own.
    def receipts
      expense_payout_receipts || super
    end

    # Tags are event-scoped. When this item is remapped to a different event, any
    # tag belonging to an event it no longer touches is orphaned (hidden on the
    # new org's event-filtered views and impossible to remove via `toggle_tag`),
    # so drop those rows. Called from Ledger::Mapping.map_primary! on a remap,
    # which saves the new mapping on a separate row — so reload the associations
    # before reading the (now-current) event off the primary ledger.
    def prune_tags_outside_event!
      reload

      event = primary_ledger&.event || primary_ledger&.card_grant&.event
      return if event.nil?

      ledger_item_tags.where.not(tag_id: event.tags.select(:id)).delete_all
    end

    # refresh! should always be called after any non-caching aspect of a ledger item changes (e.g. remapped or custom memo changes).
    # refresh! will update all cached aspects of a ledger item after this non-caching change occurs.
    # refresh! should not update any non-caching columns
    def refresh!
      # Recompute from the database, not from what this copy last loaded. One
      # map! refreshes several in-memory copies of the same item (the
      # Ledger::Mapping commit hook refreshes its own copy before the copy map!
      # was called on gets its turn), and a copy loaded before another copy
      # saved would otherwise see phantom changes: the reversed/released card
      # charge email went out once per copy. Reloading also drops association
      # caches that `after_create :map!` memoized before any mapping existed
      # (e.g. `primary_ledger` as nil).
      reload

      # Counter caches
      self.ct_count = canonical_transactions.size
      self.cpt_count = canonical_pending_transactions.size
      self.comment_count = all_comments.size
      self.not_admin_only_comment_count = all_comments.not_admin_only.size
      self.receipt_count = calculate_receipt_count

      # Timestamps
      self.intended_at = calculate_intended_at
      self.pending_at = calculate_pending_at
      self.settled_at = calculate_settled_at
      self.datetime = settled_at || pending_at || intended_at || created_at

      self.amount_cents = calculate_amount_cents
      self.author = calculate_author
      self.receipt_required = calculate_receipt_required
      self.status = calculate_status
      self.special_appearance = calculate_special_appearance
      self.system_memo = calculate_system_memo # TODO: only update this when the transaction gets its first CPT and then first CT assigned. currently it updates on every refresh
      self.memo = self.custom_memo.presence || self.system_memo.presence || fallback_memo
      self.category, self.category_assignment_strategy = calculate_category

      save!
    end

    # Updates only the cached category, for when a TransactionCategoryMapping is
    # all that changed: refresh! would recompute and save every other cached
    # column for each mapping written, including while a card charge settles.
    # Skips callbacks and PaperTrail, since this only copies the mappings.
    def refresh_category!
      category, category_assignment_strategy = calculate_category
      update_columns(category:, category_assignment_strategy:)
    end

    def map!
      Ledger::Mapper.new(ledger_item: self).run
      refresh!
    end

    def update_custom_memo!(memo)
      # TODO: remove CT and CPT updates because they are HCB code specific
      ActiveRecord::Base.transaction do
        if hcb_code.present?
          hcb_code.canonical_transactions.update_all(custom_memo: memo)
          hcb_code.canonical_pending_transactions.update_all(custom_memo: memo)
        end
        update!(custom_memo: memo)
      end

      refresh!
    end

    def humanized_type
      return "Card grant" if special_appearance&.key == "card_grant"

      case linked_object_type
      when "Invoice"
        "Invoice"
      when "Donation"
        "Donation"
      when "AchTransfer"
        "Outgoing ACH"
      when "Wire"
        "Wire"
      when "PaypalTransfer"
        "PayPal transfer"
      when "WiseTransfer"
        "Wise transfer"
      when "Check"
        "Mailed check"
      when "IncreaseCheck"
        "Mailed check"
      when "CheckDeposit"
        "Check deposit"
      when "Disbursement::Outgoing"
        "Outgoing transfer"
      when "Disbursement::Incoming"
        "Incoming transfer"
      when "StripeServiceFee"
        "Stripe service fee"
      when "BankFee"
        "Fiscal sponsorship fee"
      when "FeeRevenue"
        "Fee revenue"
      when "FeeReimbursementGroup"
        "Stripe fee reimbursements"
      when "Reimbursement::PayoutHolding"
        "Reimbursement payout holding"
      when "Reimbursement::ExpensePayout"
        "Reimbursement"
      when "CardCharge"
        "Card charge"
      else
        "Bank account transaction"
      end
    end

    def pretty_title
      amount_preposition = ["Donation", "Disbursement::Outgoing", "Disbursement::Incoming", "CardCharge", "BankFee", "FeeReimbursementGroup"].include?(linked_object_type) ? "of" : "for"

      amount_preposition = "refunded" if linked_object_type == "CardCharge" && amount_cents.positive?

      type_label = linked_object_type.in?(["Disbursement::Outgoing", "Disbursement::Incoming"]) ? "HCB transfer" : humanized_type

      "#{type_label} #{amount_preposition} #{ApplicationController.helpers.render_money(amount_cents.abs)}"
    end

    def popover_path
      "/transactions/#{hashid}?frame=true"
    end

    def icon
      return special_appearance.icon if special_appearance&.icon

      case linked_object_type
      when "Invoice"
        "payment-docs"
      when "Donation"
        if linked_object.recurring?
          "support-recurring"
        else
          "support"
        end
      when "AchTransfer"
        "payment-transfer"
      when "Wire"
        "web"
      when "PaypalTransfer"
        "paypal"
      when "WiseTransfer"
        "wise"
      when "Check"
        "email"
      when "IncreaseCheck"
        "email"
      when "CheckDeposit"
        "cheque"
      when "Disbursement::Outgoing"
        "door-leave"
      when "Disbursement::Incoming"
        "door-enter"
      when "StripeServiceFee"
        "cash" # TODO: find unique icon
      when "BankFee"
        "bank-icon"
      when "FeeRevenue"
        "bank-icon"
      when "FeeReimbursementGroup"
        "cash"
      when "Reimbursement::PayoutHolding"
        "reimbursement"
      when "Reimbursement::ExpensePayout"
        "reimbursement"
      when "CardCharge"
        linked_object.icon
      else
        "cash"
      end
    end

    def sign
      return :positive if amount_cents.positive?
      return :negative if amount_cents.negative?

      :zero
    end

    def pinnable?
      (ct_count > 0 || cpt_count > 0) && primary_ledger&.event.present?
    end

    def pinned?
      primary_mapping&.pinned? || false
    end

    # Links the item to what its transactions belong to (a transfer, an
    # invoice, ...). Runs once the item's creation has been committed; code that
    # assigns transactions inside a database transaction can call it there
    # instead, so the item is committed already linked.
    def assign_linked_object!
      # Once a linked object is assigned, it should never be changed.
      # In the event of a merger of ledger items (e.g. mapping a CT to an LI with an existing CPT),
      # the ledger item with the CPT will persist, and the ledger item with the CT will be destroyed.
      # No linked objects will be changed.
      return if linked_object.present?

      linked_object = (canonical_pending_transactions.order(date: :asc).map(&:linked_object) + canonical_transactions.order(date: :asc).map(&:linked_object_v2)).compact.first

      update!(linked_object:) if linked_object.present?
    end

    private

    def notify_card_charge_amount_changed
      mailer = CardChargeMailer.with(ledger_item: self, previous_amount_cents: amount_cents_before_last_save, amount_cents:)

      email = if saved_change_to_status? && (reversed? || released?)
                # Refunded in full, or the hold was released before it was captured.
                mailer.reversed
              elsif status_before_last_save == "settled" && settled?
                # Partially refunded, or the merchant captured more after it settled.
                mailer.amount_updated
              elsif status_before_last_save == "pending" && settled?
                # Captured, possibly at a different amount than the hold.
                mailer.settled
              end
      # A pending hold's amount moving isn't worth an email.
      return if email.nil?

      # Decide which email here, where this save's changes are still visible,
      # but only enqueue once it commits so the job never reads the old amount.
      ActiveRecord.after_all_transactions_commit { email.deliver_later }
    end

    # When the item became "intended" — a linked object with no transactions yet
    # (e.g. an unpaid invoice). Unlike pending_at/settled_at there's no
    # transaction to derive this from, so the value assigned at creation (the
    # linked object's creation time) is preserved while the item stays intended
    # and cleared once a transaction maps in.
    def calculate_intended_at
      return nil unless linked_object.present? && canonical_transactions.none? && canonical_pending_transactions.none?

      intended_at || created_at
    end

    def calculate_pending_at
      canonical_pending_transactions.order(:date, :id).first&.datetime
    end

    def calculate_settled_at
      canonical_transactions.order(:date, :id).last&.datetime
    end

    def calculate_amount_cents
      amount_cents = canonical_transactions.sum(:amount_cents)
      amount_cents += canonical_pending_transactions.outgoing.unsettled.sum(:amount_cents)

      fronted_pt_sum = canonical_pending_transactions.incoming.fronted.not_declined.sum(:amount_cents)
      settled_ct_sum = [canonical_transactions.sum(:amount_cents), 0].max
      amount_cents += [fronted_pt_sum - settled_ct_sum, 0].max

      amount_cents
    end

    def calculate_author
      case linked_object_type
      when "AchTransfer"
        linked_object&.creator
      when "CheckDeposit"
        linked_object&.created_by
      when "Check"
        linked_object&.creator
      when "IncreaseCheck"
        linked_object&.user
      when "Disbursement::Outgoing"
        linked_object&.requested_by
      when "Disbursement::Incoming"
        linked_object&.requested_by
      when "Reimbursement::ExpensePayout"
        linked_object&.expense&.report&.user
      when "PaypalTransfer"
        linked_object&.user
      when "Wire"
        linked_object&.user
      when "WiseTransfer"
        linked_object&.user
      when "CardCharge"
        linked_object&.stripe_cardholder&.user
      end
    end

    # The receipts on the expense this item pays out, when it is a reimbursement
    # payout; nil for every other item.
    def expense_payout_receipts
      linked_object&.expense&.receipts if linked_object_type == "Reimbursement::ExpensePayout"
    end

    # What everything reads as the transaction's receipt count: the badges,
    # banners, filters, card locking, the APIs and HcbCode#without_receipt?.
    # A lost receipt statement is attached as a Receipt but explains why there
    # is none, so it's left out. Receipts from before upload_method existed
    # have none, and count.
    def calculate_receipt_count
      return expense_payout_receipts&.size || 0 if linked_object_type == "Reimbursement::ExpensePayout"

      receipts.where(upload_method: nil).or(receipts.where.not(upload_method: :lost_receipt_statement)).size
    end

    def calculate_receipt_required
      amount_cents < 0 && primary_ledger&.receipt_required? && !linked_object_type.in?(["Disbursement::Outgoing", "Reimbursement::ExpensePayout", "StripeServiceFee", "BankFee", "FeeReimbursementGroup"]) && !gusto_debit?
    end

    # Gusto pulls payroll straight from an organization's account number, so
    # there is no receipt to upload. The memo of a Column ACH transaction is
    # "#{company_name} #{company_entry_description}" (see
    # RawColumnTransaction#memo), so a memo whose first word is GUSTO is one
    # whose ACH company name is GUSTO.
    def gusto_debit?
      return false unless linked_object_type.nil?

      canonical_transactions.any? do |ct|
        ct.transaction_source_type == "RawColumnTransaction" && ct.memo.to_s.split(" ", 2).first&.casecmp?("GUSTO")
      end
    end

    def calculate_status
      # An item that has a linked object but no transactions yet (e.g. an invoice
      # that has been created but not paid). The linked object keeps it from being
      # pruned once orphaned-item pruning exists. One that was rejected or
      # canceled before any transaction existed (a scheduled ACH transfer that
      # was canceled, a voided invoice) is no longer intended.
      if linked_object.present? && canonical_transactions.none? && canonical_pending_transactions.none?
        return :rejected if linked_object.try(:rejected?)
        return :canceled if linked_object.try(:canceled?) || linked_object.try(:voided?) || linked_object.try(:void_v2?)

        return :intended
      end

      unless canonical_pending_transactions.declined.any?
        return :settled if linked_object_type == "BankFee"
        return :settled if linked_object_type == "Reimbursement::ExpensePayout" && canonical_pending_transactions.exists? && canonical_transactions.none?
        return :settled if linked_object_type == "Disbursement::Outgoing" && linked_object.counterparty.canonical_pending_transactions.fronted.any?
        return :settled if linked_object_type.in?(["Disbursement::Outgoing", "Disbursement::Incoming"]) && linked_object.transferred_at.present? && !linked_object.rejected? && !linked_object.errored?
        return :settled if canonical_pending_transactions.fronted.revenue.any?
      end

      return :pending if canonical_pending_transactions.unsettled.exists?

      case linked_object_type
      when "CardCharge"
        return :released if canonical_transactions.none? && canonical_pending_transactions.any? { |cpt| cpt.raw_pending_stripe_transaction&.stripe_transaction&.dig("approved") }
      when "IncreaseCheck" # Increase checks use the same state for users canceling and ops rejecting
        return :canceled if linked_object.rejected? || linked_object.increase_stopped? || linked_object.column_stopped?
      when "Disbursement::Outgoing", "Disbursement::Incoming"
        return :canceled if linked_object.rejected? && linked_object.transferred_at.present?
      end

      return :rejected if linked_object.try(:rejected?)
      return :failed if linked_object.try(:failed?) || linked_object.try(:errored?)
      return :canceled if linked_object.try(:canceled?) || linked_object.try(:voided?) || linked_object.try(:void_v2?)
      return :reversed if linked_object.try(:reversed?)

      # A declined CPT — determine why it never settled (may have CTs)
      if CanonicalPendingDeclinedMapping.where(canonical_pending_transaction: canonical_pending_transactions).exists?
        return :declined
      elsif canonical_transactions.exists?
        return :reversed if canonical_transactions.sum(:amount_cents).zero?

        return :settled
      end

      # Nothing has mapped to this item yet
      :pending
    end

    def calculate_special_appearance
      SpecialAppearance.find_by_linked_object(linked_object)
    end

    def calculate_system_memo
      return special_appearance.memo if special_appearance&.memo

      case linked_object_type
      when "Invoice"
        "Invoice to #{linked_object.smart_memo}"
      when "Donation"
        "Donation from #{linked_object.smart_memo}"
      when "AchTransfer"
        "ACH to #{linked_object.smart_memo}"
      when "Wire"
        "Wire to #{linked_object.recipient_name}"
      when "PaypalTransfer"
        "PayPal to #{linked_object.recipient_name}"
      when "WiseTransfer"
        "Wise to #{linked_object.recipient_name}"
      when "Check"
        "Check to #{linked_object.smart_memo}"
      when "IncreaseCheck"
        "Check to #{linked_object.recipient_name}"
      when "CheckDeposit"
        "Check deposit"
      when "Disbursement::Outgoing"
        if linked_object.card_grant.present?
          "Grant to #{linked_object.card_grant.user.name}"
        elsif linked_object.destination_subledger.present?
          "Topup of grant to #{linked_object.destination_subledger.card_grant.user.name}"
        elsif linked_object.source_subledger.present? && linked_object.source_subledger.card_grant.active?
          "Withdrawal from grant to #{linked_object.source_subledger.card_grant.user.name}"
        elsif linked_object.source_subledger.present? && !linked_object.source_subledger.card_grant.active?
          "Return of funds from #{linked_object.source_subledger.card_grant.expired? ? "expired" : "canceled"} grant to #{linked_object.source_subledger.card_grant.user.name}"
        else
          "Transfer to #{linked_object.destination_event.name}"
        end
      when "Disbursement::Incoming"
        if linked_object.source_subledger.present? && linked_object.source_subledger.card_grant.active?
          "Withdrawal from grant to #{linked_object.source_subledger.card_grant.user.name}"
        elsif linked_object.source_subledger.present? && !linked_object.source_subledger.card_grant.active?
          "Return of funds from #{linked_object.source_subledger.card_grant.expired? ? "expired" : "canceled"} grant to #{linked_object.source_subledger.card_grant.user.name}"
        elsif linked_object.card_grant.present?
          "Grant to #{linked_object.card_grant.user.name}"
        elsif linked_object.destination_subledger.present?
          "Topup of grant to #{linked_object.destination_subledger.card_grant.user.name}"
        else
          "Transfer from #{linked_object.source_event.name}"
        end
      when "StripeServiceFee"
        linked_object.stripe_description
      when "BankFee"
        if linked_object.amount_cents.negative? && linked_object.fee_revenue.present?
          return "Fiscal sponsorship fee for #{linked_object.fee_revenue.start.strftime("%-m/%-d")} to #{linked_object.fee_revenue.end.strftime("%-m/%-d")}"
        elsif linked_object.amount_cents.negative?
          return "Fiscal sponsorship"
        else
          return "Fiscal sponsorship fee credit"
        end
      when "FeeRevenue"
        "Fee revenue for #{linked_object.start.strftime("%-m/%-d")} to #{linked_object.end.strftime("%-m/%-d")}"
      when "FeeReimbursementGroup"
        linked_object.memo
      when "Reimbursement::PayoutHolding"
        "Payout holding for reimbursement report #{linked_object.report.hashid}"
      when "Reimbursement::ExpensePayout"
        linked_object.expense.memo
      when "CardCharge"
        network_id = linked_object.merchant_data&.dig("network_id")
        merchant_name = YellowPages::Merchant.lookup(network_id:).name if network_id.present?
        merchant_name || linked_object.merchant_data&.dig("name") || "Card charge at unknown merchant"
      end
    end

    def fallback_memo
      self.canonical_transactions.first&.try(:smart_memo).presence || self.canonical_pending_transactions.first&.try(:smart_memo).presence || "Transaction"
    end

    # Categories are still assigned to the canonical transactions (the import
    # services, CanonicalPendingTransactionService::Settle and the set-category
    # actions write TransactionCategoryMapping rows), so the item copies the
    # category and strategy of one of its transactions' mappings: a manual one
    # over an automatic one, whichever transaction carries it, then the settled
    # transaction's over the pending one's (recategorizing a settled transaction
    # leaves its pending transaction's category behind), earliest first. Once
    # categories are written to the item directly, this only recomputes an
    # automatic category, from the linked object and the card charge's merchant
    # category, and leaves a manual one alone.
    #
    # Categories removed from TransactionCategory::Definition::ALL are ignored.
    # Transactions stay under one until a maintenance task converts them, and
    # until then saving it here would be invalid, so refresh! would raise and
    # the item's amount and status would stop updating too.
    def calculate_category
      mappings = [canonical_transactions, canonical_pending_transactions].flat_map do |transactions|
        transactions.joins(category_mapping: :category)
                    .where(transaction_categories: { slug: CATEGORIES.keys })
                    .order(:date, :id)
                    .pluck("transaction_categories.slug", "transaction_category_mappings.assignment_strategy")
      end

      mappings.find { |_slug, assignment_strategy| assignment_strategy == "manual" } || mappings.first || [nil, "automatic"]
    end

  end

end
