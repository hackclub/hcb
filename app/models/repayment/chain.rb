# frozen_string_literal: true

class Repayment
  # Ledger items linked by repayments: an expense, the transfer or money in
  # that repaid it (both sides of a transfer), and anything that repaid those in
  # turn, since an outgoing repayment transfer can itself be repaid. They all
  # share one category, so changing it on any of them changes it on all.
  #
  # Rejected and errored repayment transfers never moved money, so they don't
  # link anything.
  class Chain
    TRANSFER_SIDES = ["Disbursement::Incoming", "Disbursement::Outgoing"].freeze

    # Sets the category on the transaction and, if its ledger item is in a
    # chain, on every transaction in the chain.
    def self.set_category!(transaction, slug:, assignment_strategy: "manual")
      chain = transaction.ledger_item && new(transaction.ledger_item)
      if chain&.linked?
        chain.set_category!(slug:, assignment_strategy:)
      else
        TransactionCategoryService.new(model: transaction).set!(slug:, assignment_strategy:)
      end
    end

    # Repayments that paid this item back.
    def self.repayments_of(item)
      Repayment.not_failed.where(id: item.repayment_allocations.select(:repayment_id))
    end

    # Repayments this item paid for: as the money in marked as a repayment, or
    # as either side of a repayment transfer or of a transfer whose incoming
    # side was marked as one.
    def self.repayments_by(item)
      repayments = Repayment.not_failed
      by = repayments.where(repaying_ledger_item_id: item.id)
      return by unless item.linked_object_type.in?(TRANSFER_SIDES)

      incoming_side = Ledger::Item.where(linked_object_type: "Disbursement::Incoming", linked_object_id: item.linked_object_id)
      by.or(repayments.where(disbursement_id: item.linked_object_id))
        .or(repayments.where(repaying_ledger_item_id: incoming_side.select(:id)))
    end

    # The organization the item belongs to, and those whose expenses it
    # repaid, in turn. An organization among these repaying it would be
    # repaying itself in a circle.
    def self.upstream_events(item, seen = Set.new)
      return [] unless seen.add?(item.id)

      repaid = repayments_by(item).flat_map(&:repaid_ledger_items)
      [item.primary_ledger&.event, *repaid.flat_map { |repaid_item| upstream_events(repaid_item, seen) }].compact.uniq
    end

    def initialize(ledger_item)
      @ledger_item = ledger_item
    end

    def ledger_items
      @ledger_items ||= begin
        seen = { @ledger_item.id => @ledger_item }
        queue = [@ledger_item]
        seen_repayment_ids = Set.new

        while (item = queue.shift)
          repayments_of(item).each do |repayment|
            next unless seen_repayment_ids.add?(repayment.id)

            members_of(repayment).each do |member|
              next if seen.key?(member.id)

              seen[member.id] = member
              queue << member
            end
          end
        end

        seen.values
      end
    end

    def linked? = ledger_items.size > 1

    def transactions
      ledger_items.flat_map { |item| [*item.canonical_transactions, *item.canonical_pending_transactions] }
    end

    def set_category!(slug:, assignment_strategy: "manual")
      ActiveRecord::Base.transaction do
        transactions.each do |transaction|
          # Already on the category, e.g. the expense a new repayment takes it from: its mapping stays as is.
          next if transaction.category&.slug == slug.presence

          TransactionCategoryService.new(model: transaction).set!(slug:, assignment_strategy:)
        end

        # A transfer's side that hasn't been imported yet (e.g. a scheduled
        # transfer's incoming side) takes its category from these.
        category = TransactionCategory.find_or_create_by!(slug:) if slug.present?
        Disbursement.where(id: transfer_ids).update_all(source_transaction_category_id: category&.id, destination_transaction_category_id: category&.id)
      end
    end

    private

    def repayments_of(item)
      self.class.repayments_of(item).or(self.class.repayments_by(item)).to_a
    end

    def members_of(repayment)
      members = repayment.repaid_ledger_items.to_a
      members << repayment.repaying_ledger_item if repayment.repaying_ledger_item
      transfer = repayment.disbursement || repayment.repaying_transfer
      members.concat(Ledger::Item.where(linked_object_type: TRANSFER_SIDES, linked_object_id: transfer.id).to_a) if transfer
      members
    end

    def transfer_ids
      ledger_items.select { |item| item.linked_object_type.in?(TRANSFER_SIDES) }.map(&:linked_object_id).uniq
    end

  end

end
