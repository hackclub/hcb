# frozen_string_literal: true

module McpService
  module Tools
    class TagTransactions < Base
      MAX_TRANSACTIONS = 100

      tool_name "tag_transactions"
      title "Tag transactions"
      description <<~DESCRIPTION.squish
        Adds a tag to transactions, or removes one from them with `remove: true`.
        Tags belong to an organization: name one by its label (case-insensitive) or its ID (tag_...).
        A transaction's current tags are in its `tags` from list_transactions and get_transaction.
        If no tag with that label exists yet, pass an `emoji` to create it; without one the error lists the organization's tags.
      DESCRIPTION
      input_schema(
        properties: {
          transaction_ids: { type: "array", items: { type: "string" }, minItems: 1, maxItems: MAX_TRANSACTIONS, description: "The transactions (txn_...) to tag." },
          tag: { type: "string", description: "The tag's label (e.g. Travel) or ID (tag_...)." },
          remove: { type: "boolean", description: "Remove the tag instead of adding it (default false)." },
          emoji: { type: "string", description: "A single emoji. Creates the tag with it when no tag has that label yet (adding only)." },
          color: { type: "string", enum: Tag::COLORS, description: "The color of a tag created with `emoji` (default muted)." }
        },
        required: ["transaction_ids", "tag"]
      )
      annotations(read_only_hint: false, destructive_hint: false, idempotent_hint: true, open_world_hint: false)

      class << self
        private

        def perform(context, transaction_ids:, tag:, remove: false, emoji: nil, color: "muted")
          raise InvalidArgument, "Pass at most #{MAX_TRANSACTIONS} transactions at once." if transaction_ids.size > MAX_TRANSACTIONS

          items = transaction_ids.uniq.map do |id|
            hcb_code = find_transaction!(id)
            item = hcb_code.ledger_item
            raise ActiveRecord::RecordNotFound if item.nil?

            context.authorize!(item, :toggle_tag?)
            item
          end

          # A tag is scoped to one organization, so it's resolved (and, with an
          # emoji, created) per organization of the transactions passed.
          tags = {}
          ActiveRecord::Base.transaction do
            items.each do |item|
              event = event_of(item)
              tag_record = tags[event.id] ||= find_or_create_tag!(context, event, tag, remove:, emoji:, color:)

              context.authorize!(tag_record, :toggle_tag?)
              raise Pundit::NotAuthorizedError unless Ledger::ItemPolicy.new(context.pundit_user, item).toggle_tag?(tag_record)

              if remove
                item.tags.destroy(tag_record)
              elsif !item.tags.exists?(tag_record.id)
                item.tags << tag_record
              end
            end
          end

          {
            tags: tags.values.map { |tag_record| Serializer.tag(tag_record) },
            transactions: serialize_transactions(items.each { |item| item.tags.reset })
          }
        end

        # The organization Ledger::ItemPolicy#toggle_tag? scopes tags to. Never
        # nil here: that policy refused the item above if it has no primary ledger.
        def event_of(item)
          item.primary_ledger&.event || item.primary_ledger&.card_grant&.event
        end

        def find_or_create_tag!(context, event, tag, remove:, emoji:, color:)
          found = ::Tag.find_by_public_id(tag) || event.tags.find_by("LOWER(label) = LOWER(?)", tag)
          return found if found

          if remove || emoji.blank?
            existing = event.tags.map { |t| "#{t.emoji} #{t.label}" }
            hint = existing.any? ? "Its tags: #{existing.to_sentence}." : "It has no tags yet."
            hint += " Pass an emoji to create it." unless remove
            raise InvalidArgument, "#{event.name} has no tag \"#{tag}\". #{hint}"
          end

          context.authorize!(event, :create?, policy_class: TagPolicy)
          event.tags.create!(label: tag.strip, emoji:, color:)
        end

      end

    end
  end
end
