# frozen_string_literal: true

module AdminMcp
  module Actions
    class UntagTransaction < TagTransaction
      writes :transaction_tags, :delete,
             about: "Take a tag off a transaction.",
             example: "DELETE FROM transaction_tags WHERE transaction_id = 123 AND tag_id = 4",
             required: %w[transaction_id tag_id],
             approval: "not needed, unless the organization is transparent: its tags are public"

      def run!(_by)
        there = transaction.tags.exists?(tag.id)
        transaction.tags.destroy(tag) if there
        { changes: there ? { "tags" => [tag.label, nil] } : {}, result: { "already_done" => !there } }
      end

      def undo!(_by) = transaction.tags << tag

      def sentence = "Take “#{tag.label}” off “#{transaction.memo}”"

    end
  end
end
