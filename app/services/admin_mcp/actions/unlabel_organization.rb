# frozen_string_literal: true

module AdminMcp
  module Actions
    class UnlabelOrganization < LabelOrganization
      writes :organization_labels, :delete,
             about: "Take a staff label off an organization.",
             example: "DELETE FROM organization_labels WHERE organization_id = 12 AND label = 'Hackathon'",
             required: %w[organization_id label],
             approval: "not needed, unless the organization is listed in HCB's public directory, which shows some labels"

      def run!(_by)
        there = organization.event_tags.exists?(label.id)
        organization.event_tags.destroy(label) if there
        { changes: there ? { "labels" => [label.name, nil] } : {}, result: { "already_done" => !there } }
      end

      def undo!(_by) = organization.event_tags << label

      def sentence = "Take the label “#{label.name}” off #{organization_name(organization)}"

    end
  end
end
