# frozen_string_literal: true

module ProsemirrorService
  class Renderer
    SCHEMA = Prosemirror::Schema.tiptap.with(BlockNode)
    ALLOWED_TAGS = [*ActionView::Base.sanitized_allowed_tags, "u", "s"].freeze
    ALLOWED_ATTRIBUTES = [*ActionView::Base.sanitized_allowed_attributes, "start"].freeze

    class << self
      def render_html(json, event, is_email: false)
        content = SCHEMA.parse(json).to_phlex.call(context: { event:, is_email: })

        unsanitized_html = <<-HTML.chomp
          <div class="pm-content">
            #{content}
          </div>
        HTML

        ActionController::Base.helpers.sanitize(unsanitized_html, tags: ALLOWED_TAGS, attributes: ALLOWED_ATTRIBUTES)
      end

      def set_html(document, source_event: nil)
        map_nodes document do |node|
          if source_event.nil? && node["attrs"].present? && node["attrs"]["html"].present?
            node["attrs"].delete "html"
          elsif source_event.present? && node["attrs"].present? && node["attrs"]["id"].present?
            block = Announcement::Block.find(node["attrs"]["id"])
            node["attrs"]["html"] = block.render(event: source_event)
          end
        end
      end

      def block_ids(document)
        ids = []
        map_nodes document do |node|
          if node["attrs"].present? && node["attrs"]["id"].present?
            ids << node["attrs"]["id"]
          end
        end

        ids
      end

      def map_nodes(document, &block)
        document["content"] = document["content"].map { |node| map_node(node) { |inner| block.call(inner) } }

        document
      end

      private

      def map_node(node, &block)
        if node.is_a?(Hash)
          block.call(node)

          if node["content"].present?
            node["content"] = node["content"].map { |child| map_node(child) { |inner| block.call(inner) } }
          end
        end

        node
      end

    end

  end
end
