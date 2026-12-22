# frozen_string_literal: true

module McpService
  # Totals for list_transactions: one row over every transaction its filter
  # matches (not just the page), and optionally one row per group. Each runs as
  # a single aggregate query over the same Ledger::Item relation the page is
  # read from, so the totals always agree with what paging through would add up to.
  class TransactionSummary
    GROUP_BYS = %w[category tag author merchant type month].freeze
    MAX_GROUPS = 100

    AMOUNT = "ledger_items.amount_cents"
    AGGREGATES = [
      Arel.sql("COUNT(*)"),
      Arel.sql("COALESCE(SUM(#{AMOUNT}), 0)"),
      Arel.sql("COALESCE(SUM(#{AMOUNT}) FILTER (WHERE #{AMOUNT} > 0), 0)"),
      Arel.sql("COALESCE(SUM(#{AMOUNT}) FILTER (WHERE #{AMOUNT} < 0), 0)"),
    ].freeze

    # The category list_transactions shows for an item (Serializer#transaction):
    # its first settled transaction's category, else its first pending one's.
    CATEGORY_SLUG = Arel.sql(<<~SQL.squish)
      COALESCE(
        (SELECT transaction_categories.slug FROM canonical_transactions
          JOIN transaction_category_mappings ON transaction_category_mappings.categorizable_type = 'CanonicalTransaction'
            AND transaction_category_mappings.categorizable_id = canonical_transactions.id
          JOIN transaction_categories ON transaction_categories.id = transaction_category_mappings.transaction_category_id
          WHERE canonical_transactions.ledger_item_id = ledger_items.id
          ORDER BY canonical_transactions.id LIMIT 1),
        (SELECT transaction_categories.slug FROM canonical_pending_transactions
          JOIN transaction_category_mappings ON transaction_category_mappings.categorizable_type = 'CanonicalPendingTransaction'
            AND transaction_category_mappings.categorizable_id = canonical_pending_transactions.id
          JOIN transaction_categories ON transaction_categories.id = transaction_category_mappings.transaction_category_id
          WHERE canonical_pending_transactions.ledger_item_id = ledger_items.id
          ORDER BY canonical_pending_transactions.id LIMIT 1)
      )
    SQL

    # `items` is the filtered Ledger::Item relation list_transactions pages through.
    def initialize(items)
      @items = items.unscope(:order, :preload)
    end

    def totals
      row(@items.pick(*AGGREGATES))
    end

    # Groups ordered by the money they moved, biggest first (months oldest first),
    # with at most MAX_GROUPS of them (the newest months).
    def groups(group_by)
      groups = grouped_rows(group_by).map { |raw, *aggregates| [raw, row(aggregates)] }
      groups = merge_types(groups) if group_by == "type"
      groups = group_by == "month" ? groups.sort_by { |raw, _| raw.to_s } : groups.sort_by { |raw, totals| [-totals[:total_cents].abs, raw.to_s] }

      # Only the groups returned are named, so an organization that has charged
      # at thousands of merchants doesn't load a charge for each one.
      shown = group_by == "month" ? groups.last(MAX_GROUPS) : groups.first(MAX_GROUPS)
      keys = keys_for(group_by, shown.map(&:first))

      { groups: shown.map { |raw, totals| keys.fetch(raw).merge(totals) }, has_more_groups: groups.size > MAX_GROUPS }
    end

    private

    def grouped_rows(group_by)
      case group_by
      when "category"
        @items.group(CATEGORY_SLUG).pluck(CATEGORY_SLUG, *AGGREGATES)
      when "tag"
        @items.left_joins(:ledger_item_tags).group("ledger_items_tags.tag_id").pluck("ledger_items_tags.tag_id", *AGGREGATES)
      when "author"
        @items.group(:author_id).pluck(:author_id, *AGGREGATES)
      when "merchant"
        items_with_card_charges.group("card_charges.merchant_network_id").pluck("card_charges.merchant_network_id", *AGGREGATES)
      when "type"
        @items.group(:linked_object_type).pluck(:linked_object_type, *AGGREGATES)
      when "month"
        month = Arel.sql("TO_CHAR(DATE_TRUNC('month', ledger_items.datetime), 'YYYY-MM')")
        @items.group(month).pluck(month, *AGGREGATES)
      else
        raise Tools::InvalidArgument, "Unknown group_by: #{group_by.to_json}. Use one of: #{GROUP_BYS.join(", ")}."
      end
    end

    # Each group's key is what list_transactions' `query` filters take for it
    # (a tag's id, an author's slug, a category's slug, a merchant's id, a type),
    # so a group's transactions can be listed by filtering on its key. Keyed by
    # the raw value grouped on.
    def keys_for(group_by, raws)
      case group_by
      when "category"
        raws.index_with { |slug| { key: slug, label: slug ? TransactionCategory::Definition::ALL[slug]&.label || slug : "Uncategorized" } }
      when "tag"
        tags = Tag.where(id: raws.compact).index_by(&:id)
        raws.index_with { |id| id ? { key: tags[id]&.public_id, label: tags[id]&.label } : { key: nil, label: "Untagged" } }
      when "author"
        users = User.where(id: raws.compact).index_by(&:id)
        raws.index_with { |id| id ? { key: users[id]&.slug, label: users[id]&.name } : { key: nil, label: "No author" } }
      when "merchant"
        names = merchant_names(raws.compact)
        raws.index_with { |network_id| { key: network_id, label: network_id ? names[network_id] : "No merchant" } }
      when "type"
        raws.index_with { |type| { key: type, label: type ? type.humanize : "Other" } }
      else
        raws.index_with { |raw| { key: raw, label: raw } }
      end
    end

    # Named like Event#merchants: a merchant YellowPages doesn't know is named
    # for what Stripe called it on its newest charge among the items. Those are
    # loaded all in one go.
    def merchant_names(network_ids)
      names = network_ids.index_with { |network_id| YellowPages::Merchant.lookup(network_id:).name.presence }
      unknown = network_ids.select { |network_id| names[network_id].nil? }
      return names if unknown.empty?

      charge_ids = items_with_card_charges.where(card_charges: { merchant_network_id: unknown })
                                          .group("card_charges.merchant_network_id")
                                          .pluck(Arel.sql("MAX(card_charges.id)"))
      charges = CardCharge.includes(:raw_stripe_transactions, :raw_pending_stripe_transaction).where(id: charge_ids).index_by(&:merchant_network_id)

      names.to_h { |network_id, name| [network_id, name || charges[network_id]&.stripe_merchant_name || network_id] }
    end

    def items_with_card_charges
      @items.joins("LEFT JOIN card_charges ON ledger_items.linked_object_type = 'CardCharge' AND card_charges.id = ledger_items.linked_object_id")
    end

    # Several classes share one `type` (mailed_check is Check and IncreaseCheck),
    # and some have none.
    def merge_types(groups)
      groups.group_by { |klass, _| QueryTranslator::TYPE_BY_CLASS[klass] }.map do |type, members|
        [type, members.map(&:last).reduce { |sum, totals| sum.merge(totals) { |_, a, b| a + b } }]
      end
    end

    def row((count, total, incoming, outgoing))
      { count: count.to_i, total_cents: total.to_i, incoming_cents: incoming.to_i, outgoing_cents: outgoing.to_i }
    end

  end
end
