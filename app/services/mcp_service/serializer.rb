# frozen_string_literal: true

module McpService
  # Compact JSON shapes for MCP tool results. These are deliberately smaller
  # than the v4 API's views: tool results end up in a model's context window,
  # so we only include what's useful for reasoning about a transaction.
  module Serializer
    EXPENSE_TYPES = {
      "Reimbursement::Expense::Mileage" => "mileage",
      "Reimbursement::Expense::Fee"     => "fee"
    }.freeze

    module_function

    def organization(event, role: nil, include_balance: false)
      {
        id: event.public_id,
        name: event.name,
        slug: event.slug,
        role:,
        parent_id: event.parent&.public_id,
        balance_cents: (event.balance_available if include_balance),
        url: url_helpers.event_url(event)
      }.compact
    end

    # A card charge YellowPages can't name is named for what Stripe called the
    # merchant, which is on the charge's raw Stripe transactions: whole Stripe
    # objects. Like Event#merchants, load those for only the charges that need
    # them, all in one go.
    def transactions(items)
      charges = items.filter_map { |item| item.linked_object if item.linked_object_type == "CardCharge" }
      unnamed_charges = charges.select { |charge| YellowPages::Merchant.lookup(network_id: charge.merchant_network_id).name.blank? }
      ActiveRecord::Associations::Preloader.new(records: unnamed_charges, associations: [:raw_stripe_transactions, :raw_pending_stripe_transaction]).call

      items.map { |item| transaction(item) }
    end

    # `item` is a Ledger::Item that has an HCB code (as every item a ledger shows does).
    def transaction(item)
      hcb_code = item.hcb_code
      event = item.primary_ledger&.event || item.primary_ledger&.card_grant&.event || hcb_code.event

      # Settled transactions before pending ones, as Repayment::Allocation#repaid_category
      # and TransactionCategoryService#card_charge_category_mapping read them:
      # recategorizing a settled transaction leaves its pending one's category
      # behind, so when the two disagree the settled one is current.
      transaction_category = [*item.canonical_transactions.sort_by(&:id), *item.canonical_pending_transactions.sort_by(&:id)].filter_map(&:category).first

      {
        id: item.public_id,
        # Deprecated: the HcbCode ID (txn_...) that `id` used to be.
        legacy_id: hcb_code.public_id,
        date: item.datetime&.to_date&.iso8601,
        amount_cents: item.amount_cents,
        amount: money(item.amount_cents),
        memo: item.memo,
        type: QueryTranslator::TYPE_BY_CLASS[item.linked_object_type],
        type_label: item.humanized_type,
        status: item.status,
        has_receipt: item.receipt_count.positive?,
        receipt_required: !!item.receipt_required?,
        receipt_count: item.receipt_count,
        missing_receipt: item.missing_receipt?,
        marked_no_or_lost_receipt: item.marked_no_or_lost_receipt_at.present?,
        author: item.author && user(item.author),
        category: transaction_category && category(transaction_category.definition),
        tags: item.tags.map { |item_tag| tag(item_tag) },
        merchant: (card_charge_merchant(item.linked_object) if item.linked_object_type == "CardCharge"),
        organization: event && { id: event.public_id, name: event.name },
        url: url_helpers.hcb_code_url(hcb_code)
      }
    end

    # The shapes below are what list_transactions' filters take, so a value
    # read off a transaction (or list_filter_values) can go straight into a
    # query: author takes the slug, tag the ID, category the slug and merchant
    # the ID.

    def user(user)
      { slug: user.slug, name: user.name }
    end

    def tag(tag)
      { id: tag.public_id, label: tag.label }
    end

    # `definition` is a TransactionCategory::Definition.
    def category(definition)
      { slug: definition.slug, label: definition.label }
    end

    # `network_id` is the card network's merchant ID (CardCharge#merchant_network_id).
    def merchant(network_id, name)
      { id: network_id, name: }
    end

    # Named as Event#merchant_name names a merchant: YellowPages first, then
    # what Stripe called it.
    def card_charge_merchant(charge)
      name = YellowPages::Merchant.lookup(network_id: charge.merchant_network_id).name.presence || charge.stripe_merchant_name

      merchant(charge.merchant_network_id, name)
    end

    def receipt(receipt)
      {
        id: receipt.public_id,
        filename: receipt.file.blob&.filename&.to_s,
        content_type: receipt.file.blob&.content_type,
        uploaded_at: receipt.created_at.iso8601
      }
    end

    # `amount_cents` is Reimbursement::Report#amount_cents, passed in so a list
    # can work it out for every report at once (Report.amount_cents_by_id).
    # Payout details (the reimbursee's payout method, bank details, address)
    # are left out: Reimbursement::ReportPolicy#payout_methods? guards them.
    def reimbursement_report(report, amount_cents:)
      event = report.event

      {
        id: report.public_id,
        name: report.name,
        status: report.aasm_state,
        status_label: report.status_text,
        currency: report.currency,
        amount_cents:,
        amount: money(amount_cents, report.currency),
        maximum_amount_cents: report.maximum_amount_cents,
        creator: user(report.user),
        reviewer: report.reviewer && user(report.reviewer),
        organization: event && { id: event.public_id, name: event.name },
        created_at: report.created_at.iso8601,
        submitted_at: report.submitted_at&.iso8601,
        reimbursement_requested_at: report.reimbursement_requested_at&.iso8601,
        reimbursement_approved_at: report.reimbursement_approved_at&.iso8601,
        reimbursed_at: report.reimbursed_at&.iso8601,
        rejected_at: report.rejected_at&.iso8601,
        url: url_helpers.reimbursement_report_url(report)
      }.compact
    end

    # `expense` is a Reimbursement::Expense with its report and receipts loaded.
    def reimbursement_expense(expense)
      category = TransactionCategory::Definition::ALL[expense.transaction_category_slug]

      {
        id: expense.public_id,
        memo: expense.memo,
        description: expense.description.presence,
        type: EXPENSE_TYPES.fetch(expense.type, "standard"),
        miles: (expense.value.to_f if expense.type == "Reimbursement::Expense::Mileage"),
        currency: expense.currency,
        amount_cents: expense.amount_cents,
        amount: money(expense.amount_cents, expense.currency),
        category: category && self.category(category),
        status: expense.rejected? ? "rejected" : expense.aasm_state,
        approved: expense.approved?,
        has_receipt: expense.receipts.any?,
        receipt_count: expense.receipts.size,
        created_at: expense.created_at.iso8601
      }.compact
    end

    def money(cents, currency = "USD")
      return Money.from_cents(cents, currency).format unless currency == "USD"

      ApplicationController.helpers.render_money(cents)
    end

    def url_helpers
      Rails.application.routes.url_helpers
    end

  end
end
