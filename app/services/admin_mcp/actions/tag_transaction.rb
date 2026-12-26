# frozen_string_literal: true

module AdminMcp
  module Actions
    class TagTransaction < Base
      writes :transaction_tags, :insert,
             about: "Put one of the organization's tags on a transaction.",
             example: "INSERT INTO transaction_tags (transaction_id, tag_id) VALUES (123, 4)",
             required: %w[transaction_id tag_id],
             approval: "not needed, unless the organization is transparent: its tags are public"

      def authorize!(user)
        raise Authz::Forbidden unless Ledger::ItemPolicy.new(transaction, user:).toggle_tag?(tag)
      end

      def internal_and_reversible? = organization.present? && !organization.is_public?

      def run!(_by)
        already = transaction.tags.exists?(tag.id)
        transaction.tags << tag unless already
        { changes: already ? {} : { "tags" => [nil, tag.label] }, result: { "already_done" => already } }
      end

      def reversible? = action.changes_made.present?
      def undo!(_by) = transaction.tags.destroy(tag)

      def sentence = "Tag “#{transaction.memo}” with “#{tag.label}”"
      def facts = [{ label: "Transaction", value: transaction.memo, url: urls.ledger_item_url(transaction), user_written: true }, { label: "Tag", value: tag.label, user_written: true }, organization_fact("Organization", organization)]
      def risks = organization&.is_public? ? ["#{organization.name} is transparent, so anyone can see its tags"] : []
      def organization_ids = [organization&.id]
      def card_grant_id = transaction.primary_ledger&.card_grant_id
      def record = transaction

      private

      def transaction = @transaction ||= find(Ledger::Item, :transaction_id, "transaction", table: "transactions")
      def tag = @tag ||= find(Tag, :tag_id, "tag", table: "tags")
      def organization = transaction.primary_ledger&.event || transaction.primary_ledger&.card_grant&.event

    end
  end
end
