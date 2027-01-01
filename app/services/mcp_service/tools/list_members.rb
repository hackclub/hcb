# frozen_string_literal: true

module McpService
  module Tools
    class ListMembers < Base
      DEFAULT_LIMIT = 25
      MAX_LIMIT = 100

      tool_name "list_members"
      title "List members"
      description <<~DESCRIPTION.squish
        Lists an organization's team, newest first: each member's name, slug, role
        (owner, manager, member or reader), whether they're an owner (the role for whoever signed the organization's
        fiscal sponsorship contract) and when they joined. Also lists the invitations that haven't been accepted, rejected or
        cancelled yet (pending_invitations), with the invitee's first name and last initial when HCB knows them, their role and
        when the invitation was sent. Emails are left out unless you set `include_emails`; even then,
        invitees' emails are shown only to the organization's own members.
        People who only have access through a parent organization aren't listed.
        A member's slug is what list_transactions' author filter takes.
        Page through members with `offset`; pending_invitations are all listed on the first page
        (offset 0) and left out of later ones.
      DESCRIPTION
      input_schema(
        properties: {
          organization_id: { type: "string", description: "The organization's ID (org_...) or slug, from list_organizations." },
          limit: { type: "integer", minimum: 1, maximum: MAX_LIMIT, description: "How many members to return (default #{DEFAULT_LIMIT})." },
          offset: { type: "integer", minimum: 0, description: "How many members to skip, for paging (default 0)." },
          include_emails: { type: "boolean", description: "Whether to include members' and invitees' email addresses (default false). Only set this when you need them." }
        },
        required: ["organization_id"]
      )
      annotations(read_only_hint: true, destructive_hint: false, idempotent_hint: true, open_world_hint: false)

      class << self
        private

        def perform(context, organization_id:, limit: DEFAULT_LIMIT, offset: 0, include_emails: false)
          event = find_organization!(organization_id)
          # As the v4 API's organizer_positions index.
          context.authorize!(event, :show_in_v4?)

          page = event.organizer_positions.includes(:user).order(created_at: :desc, id: :desc)
                      .offset(offset).limit(limit + 1).to_a
          has_more = page.size > limit

          {
            organization: Serializer.organization(event),
            members: page.first(limit).map { |position| member(position, include_emails:) },
            pending_invitations: (pending_invitations(context, event, include_emails:) if offset.zero? && context.allowed_to?(event, :index_in_v4?)),
            has_more:,
            next_offset: (offset + limit if has_more)
          }.compact
        end

        # The v4 API shows every member's email to anyone who can list them
        # (Api::V4::ApplicationHelper#shares_org_with?: the member's organization
        # is one the viewer can read). Here they're opt-in, so they don't reach
        # the AI client unless they're needed.
        def member(position, include_emails:)
          Serializer.user(position.user).merge(
            email: (position.user.email if include_emails),
            role: position.role,
            signee: position.owner?,
            joined_at: position.created_at.iso8601
          ).compact
        end

        # As the v4 API's organizer_position_invites index. Like its view, the
        # invitee's email is shown only to those OrganizerPositionInvitePolicy#index?
        # allows: the organization's own members, not those of a parent organization.
        def pending_invitations(context, event, include_emails:)
          invitations = event.organizer_position_invites.pending.includes(:user).order(created_at: :desc, id: :desc).to_a
          return [] if invitations.empty?

          show_emails = include_emails && context.allowed_to?(invitations.first, :index?)

          invitations.map do |invitation|
            invitee = invitation.user

            {
              id: invitation.public_id,
              # Shortened ("Fiona H"), as the v4 API has it: they haven't joined, so anyone
              # can be invited to see it. It falls back to the start of the email, so only
              # for invitees who've set a name.
              invitee_name: (invitee.initial_name if invitee.preferred_name.present? || invitee.full_name.present?),
              invitee_email: (invitee.email if show_emails),
              role: invitation.role,
              signee: invitation.owner?,
              sent_at: invitation.created_at.iso8601
            }.compact
          end
        end

      end

    end
  end
end
