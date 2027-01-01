# frozen_string_literal: true

module ProsemirrorService
  class BlockNode < Prosemirror::NodeType
    group :block
    aliases "Announcement::Block::DonationGoal",
            "Announcement::Block::DonationSummary",
            "Announcement::Block::HcbCode",
            "Announcement::Block::TopCategories",
            "Announcement::Block::TopMerchants",
            "Announcement::Block::TopTags",
            "Announcement::Block::TopUsers"

    prop :id, _Union?(Integer, String)

    def view_template
      div { raw safe(block_html) } # rubocop:disable Rails/OutputSafety
    end

    private

    def block_html
      Announcement::Block.find(@id).render(**context)
    rescue ActiveRecord::RecordNotFound
      Announcements::BlocksController.renderer.render(partial: "announcements/blocks/unknown_block")
    end

  end
end
