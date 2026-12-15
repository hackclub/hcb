# frozen_string_literal: true

module HcbMcp
  module Tools
    # JSON Schemas for tool results (MCP `outputSchema`), matching HcbMcp::Serializer.
    module Schemas
      def self.nullable(type)
        { type: [type, "null"] }
      end

      ORGANIZATION_SUMMARY = {
        type: "object",
        properties: {
          id: { type: "string", description: "Organization ID (org_…)." },
          name: { type: "string" },
          slug: { type: "string" },
        },
        required: %w[id name slug],
      }.freeze

      ORGANIZATION = {
        type: "object",
        properties: {
          **ORGANIZATION_SUMMARY[:properties],
          role: { **nullable("string"), description: "Your role: reader, member, or manager." },
          url: { type: "string" },
        },
        required: %w[id name slug url],
      }.freeze

      CARD_CHARGE = {
        type: %w[object null],
        description: "Card details, for card charges only.",
        properties: {
          merchant: {
            type: "object",
            properties: {
              name: nullable("string"),
              smart_name: { **nullable("string"), description: "Cleaned-up merchant name; best for matching." },
              city: nullable("string"),
              country: nullable("string"),
            },
          },
          spent_at: { **nullable("string"), description: "When the purchase was made (ISO 8601). Match receipt dates against this, not `date`." },
          merchant_amount_cents: { **nullable("integer"), description: "Amount in the merchant's currency, for foreign purchases." },
          merchant_currency: nullable("string"),
          wallet: { **nullable("string"), description: "Mobile wallet used (e.g. apple_pay), if any. Receipts then show the wallet's card number, not the card's last4." },
          card: {
            type: %w[object null],
            properties: {
              id: { type: "string" },
              name: nullable("string"),
              last4: nullable("string"),
              cardholder: nullable("string"),
            },
          },
        },
      }.freeze

      TRANSACTION = {
        type: "object",
        properties: {
          id: { type: "string", description: "Transaction ID (txn_…)." },
          amount_cents: { type: "integer", description: "Negative for money spent." },
          date: { type: "string", description: "Settlement date (YYYY-MM-DD)." },
          memo: { type: "string" },
          status: { type: "string", description: "pending, settled, declined, reversed, …" },
          missing_receipt: { type: "boolean" },
          receipt_count: { type: "integer" },
          organization: { anyOf: [ORGANIZATION_SUMMARY, { type: "null" }] },
          card_charge: CARD_CHARGE,
          url: { type: "string", description: "The transaction on HCB." },
        },
        required: %w[id amount_cents date memo status missing_receipt receipt_count url],
      }.freeze

      RECEIPT = {
        type: "object",
        properties: {
          id: { type: "string", description: "Receipt ID (rct_…)." },
          filename: { type: "string" },
          content_type: { type: "string" },
          uploaded_at: { type: "string" },
          uploader: nullable("string"),
          transaction_id: { **nullable("string"), description: "The transaction it's attached to; null in the Receipt Bin." },
          url: { type: "string" },
        },
        required: %w[id filename content_type uploaded_at url],
      }.freeze

      def self.page_of(key, item_schema)
        {
          type: "object",
          properties: {
            key => { type: "array", items: item_schema },
            next_page: { **nullable("integer"), description: "Pass as `page` to get more results; null when there are none." },
          },
          required: [key.to_s, "next_page"],
        }
      end

      READ_ONLY = { read_only_hint: true, destructive_hint: false, idempotent_hint: true, open_world_hint: false }.freeze
      UPLOAD = { read_only_hint: false, destructive_hint: false, idempotent_hint: false, open_world_hint: false }.freeze
    end
  end
end
