# frozen_string_literal: true

module AdminMcp
  module Actions
    class RenameTransaction < Base
      writes :transactions, :update,
             about: "Change a transaction's memo. NULL goes back to HCB's own memo.",
             example: "UPDATE transactions SET memo = 'Venue deposit' WHERE id = 123",
             required: %w[id memo],
             sets: { "memo" => :any },
             approval: "not needed, unless the organization is transparent: its memos are public"

      def authorize!(user) = authz(user).authorize!(transaction, to: :rename?)
      def internal_and_reversible? = organization.present? && !organization.is_public?

      def run!(_by)
        before = transaction.custom_memo
        transaction.update_custom_memo!(memo)
        { changes: { "custom_memo" => [before, memo] } }
      end

      def reversible? = true

      def undo!(_by)
        raise Error, "Someone has changed this memo since, so undoing would lose their change." if transaction.reload.custom_memo != memo

        transaction.update_custom_memo!(action.changes_made["custom_memo"].first)
      end

      def sentence = memo ? "Rename “#{transaction.memo}” to “#{memo}”" : "Put back HCB's memo for “#{transaction.memo}”"
      def facts = [{ label: "Transaction", value: transaction.memo, url: urls.ledger_item_url(transaction), user_written: true }, organization_fact("Organization", organization)]
      def risks = organization&.is_public? ? ["#{organization.name} is transparent, so anyone can see its memos"] : []
      def organization_ids = [organization&.id]
      def card_grant_id = transaction.primary_ledger&.card_grant_id
      def record = transaction
      def state = { "memo" => transaction.memo }

      private

      def transaction = @transaction ||= find(Ledger::Item, :id, "transaction", table: "transactions")
      def memo = text(:memo, max: 500)
      def organization = transaction.primary_ledger&.event || transaction.primary_ledger&.card_grant&.event

    end
  end
end
