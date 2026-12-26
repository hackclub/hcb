# frozen_string_literal: true

module AdminMcp
  module Actions
    class LabelOrganization < Base
      writes :organization_labels, :insert,
             about: "Put a staff label on an organization.",
             example: "INSERT INTO organization_labels (organization_id, label) VALUES (12, 'Hackathon')",
             required: %w[organization_id label],
             approval: "not needed, unless the organization is listed in HCB's public directory, which shows some labels"

      def authorize!(user)
        authorize_organization!(user, organization, :toggle_event_tag?)
        authz(user).authorize!(label, to: :toggle_event_tag?)
      end

      # The public directory (Api::Directory) sorts organizations by these.
      def internal_and_reversible? = !(organization.is_public? && organization.is_indexable?)

      def run!(_by)
        already = organization.event_tags.exists?(label.id)
        organization.event_tags << label unless already
        { changes: already ? {} : { "labels" => [nil, label.name] }, result: { "already_done" => already } }
      end

      def reversible? = action.changes_made.present?
      def undo!(_by) = organization.event_tags.destroy(label)

      def sentence = "Label #{organization_name(organization)} “#{label.name}”"
      def facts = [organization_fact("Organization", organization, :organization_id), { label: "Label", value: label.name }]
      def risks = organization.nil? || internal_and_reversible? ? [] : ["#{organization.name} is in the public directory, which can show this"]
      def organization_ids = [organization&.id]
      def record = organization

      private

      def organization = @organization ||= find(Event, :organization_id, "organization", table: "organizations")
      def label = @label ||= EventTag.find_by(name: text(:label, required: true)) || raise(Error, "There's no label called #{params["label"]}. The labels are: #{EventTag.order(:name).pluck(:name).uniq.join(", ")}.")

    end
  end
end
