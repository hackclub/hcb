# frozen_string_literal: true

module HcbMcp
  # The JSON shapes MCP tools return. They follow the v4 API's field names
  # (`amount_cents`, `card_charge.merchant.smart_name`, `txn_…` IDs) so an
  # assistant that knows one knows the other, but only carry what's useful for
  # finding a transaction and matching a receipt to it.
  module Serializer
    extend StripeAuthorizationsHelper

    def self.user(user, scopes:)
      {
        id: user.public_id,
        name: user.name,
        email: user.email,
        scopes:,
      }
    end

    def self.organization(event, user: nil)
      position = user && event.organizer_positions.find_by(user:)

      {
        id: event.public_id,
        name: event.name,
        slug: event.slug,
        role: position&.role,
        url: url_helpers.event_url(event),
      }
    end

    def self.transaction(item)
      hcb_code = item.hcb_code
      event = item.primary_ledger&.event || item.primary_ledger&.card_grant&.event || hcb_code.event

      {
        id: hcb_code.public_id,
        amount_cents: item.amount_cents,
        date: item.datetime.to_date.iso8601,
        memo: item.memo,
        status: item.status,
        missing_receipt: item.missing_receipt?,
        receipt_count: item.receipt_count,
        organization: event && { id: event.public_id, name: event.name, slug: event.slug },
        card_charge: card_charge(hcb_code),
        url: url_helpers.hcb_code_url(hcb_code),
      }
    end

    def self.card_charge(hcb_code)
      return nil unless hcb_code.stripe_card? || hcb_code.stripe_force_capture?

      authorization = hcb_code.pt&.raw_pending_stripe_transaction&.stripe_transaction
      settled = hcb_code.ct&.raw_stripe_transaction&.stripe_transaction
      source = authorization || settled
      return nil if source.nil?

      merchant = source["merchant_data"] || {}
      card = hcb_code.stripe_card

      {
        merchant: {
          name: merchant["name"],
          smart_name: merchant["name"].present? ? humanized_merchant_name(merchant) : nil,
          city: merchant["city"],
          country: merchant["country"],
        },
        spent_at: source["created"] && Time.at(source["created"]).utc.iso8601,
        merchant_amount_cents: source["merchant_amount"]&.abs,
        merchant_currency: source["merchant_currency"]&.upcase,
        wallet: authorization&.dig("wallet"),
        card: card && {
          id: card.public_id,
          name: card.name,
          last4: card.initially_activated? ? card.last4 : nil,
          cardholder: card.user&.name,
        },
      }
    end

    def self.receipt(receipt)
      {
        id: receipt.public_id,
        filename: receipt.file.blob.filename.to_s,
        content_type: receipt.file.blob.content_type,
        uploaded_at: receipt.created_at.utc.iso8601,
        uploader: receipt.user&.name,
        transaction_id: receipt.hcb_code&.public_id,
        url: receipt.url,
      }
    end

    def self.url_helpers
      Rails.application.routes.url_helpers
    end

  end
end
