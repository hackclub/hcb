# frozen_string_literal: true

module McpService
  # Compact JSON shapes for MCP tool results. These are deliberately smaller
  # than the v4 API's views: tool results end up in a model's context window,
  # so we only include what's useful for reasoning about a transaction.
  module Serializer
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

    # `item` is a Ledger::Item that has an HCB code (as every item a ledger shows does).
    def transaction(item)
      hcb_code = item.hcb_code
      event = item.primary_ledger&.event || item.primary_ledger&.card_grant&.event || hcb_code.event

      {
        id: hcb_code.public_id,
        date: item.datetime&.to_date&.iso8601,
        amount_cents: item.amount_cents,
        amount: money(item.amount_cents),
        memo: item.memo,
        type: item.humanized_type,
        status: item.status,
        has_receipt: item.receipt_count.positive?,
        receipt_required: !!item.receipt_required?,
        receipt_count: item.receipt_count,
        missing_receipt: item.missing_receipt?,
        marked_no_or_lost_receipt: item.marked_no_or_lost_receipt_at.present?,
        tags: item.tags.map(&:label),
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

    def receipt(receipt)
      {
        id: receipt.public_id,
        filename: receipt.file.blob&.filename&.to_s,
        content_type: receipt.file.blob&.content_type,
        uploaded_at: receipt.created_at.iso8601
      }
    end

    def money(cents)
      ApplicationController.helpers.render_money(cents)
    end

    def url_helpers
      Rails.application.routes.url_helpers
    end

  end
end
