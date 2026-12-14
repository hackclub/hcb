# frozen_string_literal: true

module Api
  module V5
    module Representation
      module_function

      def organization(event)
        identity(event, "organization").merge(name: event.name, transparent: event.is_public?)
      end

      def public_transaction(item)
        identity(item, "transaction").merge(amount_cents: item.amount_cents, currency: "USD", status: item.status)
      end

      def organizer_transaction(item)
        public_transaction(item).merge(memo: item.memo)
      end

      def memo_update(item)
        identity(item, "transaction").merge(custom_memo: item.custom_memo)
      end

      def identity(record, object)
        {
          id: record.public_id,
          object: object,
          created_at: record.created_at.utc.iso8601,
          updated_at: record.updated_at.utc.iso8601
        }
      end
    end
  end
end
