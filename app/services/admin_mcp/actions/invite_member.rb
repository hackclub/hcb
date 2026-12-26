# frozen_string_literal: true

module AdminMcp
  module Actions
    class InviteMember < Base
      writes :organization_invites, :insert,
             about: "Email someone an invitation to an organization's team. role is reader, member or manager.",
             example: "INSERT INTO organization_invites (organization_id, email, role) VALUES (12, 'sam@example.com', 'member')",
             required: %w[organization_id email role]

      def authorize!(user)
        return authz(user).authorize!(Event, to: :create?) unless organization

        authz(user).authorize!(OrganizerPositionInvite.new(event: organization), to: :create?)
      end

      def check!
        raise Error, "role must be one of #{OrganizerPositionInvite.roles.keys.join(", ")}." unless OrganizerPositionInvite.roles.key?(param(:role))
        raise Error, "That isn't an email address." unless text(:email, required: true).match?(URI::MailTo::EMAIL_REGEXP)
        raise Error, "They're already on the team." if organization&.users&.exists?(email:)
      end

      # Sends an email, which nothing can take back.
      def atomic? = false

      def run!(_by)
        service = OrganizerPositionInviteService::Create.new(event: organization, sender: connection.user, user_email: email, role: param(:role))
        service.run!
        { result: { "id" => service.model.id }, changes: { "invite" => [nil, email] } }
      end

      def sentence = "Invite #{email} to #{organization_name(organization)} as a #{param(:role)}"

      def facts
        person = User.find_by(email:)
        [
          { label: "Invite", value: email, detail: person ? "#{person.name}, on HCB since #{person.created_at.to_date.to_fs(:long)}" : "They don't have an HCB account yet" },
          { label: "As", value: param(:role).to_s.capitalize },
          organization_fact("To", organization, :organization_id),
        ]
      end

      def risks = [("Managers can send money and invite others" if param(:role) == "manager"), ("They're new to HCB" unless User.exists?(email:))].compact
      def high_stakes? = param(:role) == "manager"
      def organization_ids = [organization&.id]
      def related_records = [organization].compact
      def record = OrganizerPositionInvite.find_by(id: action.result["id"])

      private

      def organization = @organization ||= find(Event, :organization_id, "organization", table: "organizations")
      def email = text(:email).to_s.downcase

    end
  end
end
