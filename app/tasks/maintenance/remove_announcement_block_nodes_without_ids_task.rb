# frozen_string_literal: true

module Maintenance
  # Some announcements were saved with block nodes whose `attrs.id` is nil (all
  # DonationGoal blocks in prod). They render as the unknown block placeholder
  # and would fail the `content_has_block_ids` validation on their next save,
  # so drop those nodes from the content. Run once after deploying.
  class RemoveAnnouncementBlockNodesWithoutIdsTask < MaintenanceTasks::Task
    def collection
      Announcement.with_deleted.where("content::text LIKE ?", "%Announcement::Block::%")
    end

    def process(announcement)
      content = announcement.content
      return unless content.is_a?(Hash) && content["content"].is_a?(Array)

      cleaned = strip_blocks_without_ids(content["content"])
      return if cleaned == content["content"]

      announcement.update_column(:content, content.merge("content" => cleaned))
    end

    private

    def strip_blocks_without_ids(nodes)
      nodes.filter_map do |node|
        next node unless node.is_a?(Hash)

        attrs = node["attrs"]
        next if node["type"].to_s.start_with?("Announcement::Block::") && !(attrs.is_a?(Hash) && attrs["id"].present?)

        node["content"].is_a?(Array) ? node.merge("content" => strip_blocks_without_ids(node["content"])) : node
      end
    end

  end
end
