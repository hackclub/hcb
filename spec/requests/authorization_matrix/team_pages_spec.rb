# frozen_string_literal: true

require "rails_helper"

# Who gets through the removal request and invitation pages, and which rule
# each page asks.
RSpec.describe "Authorization matrix: removal requests and invitations", type: :request do
  def removal_request_on(event)
    OrganizerPositionDeletionRequest.create!(organizer_position: create(:organizer_position, event:, role: :member), submitted_by: create(:user), reason: "Left the team")
  end

  describe "GET /organizer_position_deletion_requests/:id" do
    role_matrix(interface: :web, allowed: %i[auditor admin], authorizes: ->(_event) { [:review?, @opdr] }) do |_user, event|
      get organizer_position_deletion_request_path(@opdr = removal_request_on(event))
    end
  end

  # Only staff get a link from the team page to a pending removal request.
  describe "GET /:event_id/team with a pending removal request" do
    AuthorizationMatrix::PERSONAS.each do |persona|
      staff = persona.in?(%i[auditor admin])

      it "#{staff ? "links" : "doesn't link"} #{persona.to_s.tr("_", " ")} to the request", **authz_world_metadata(persona, -> { authz_org(transparent: true) }) do
        event, user = authz_world
        opdr = removal_request_on(event)
        authz_sign_in(user)

        get event_team_path(event)

        expect(response).to have_http_status(:ok)
        expect(response.body.include?(organizer_position_deletion_request_path(opdr))).to be(staff)
      end
    end
  end

  describe "GET /invites/:id for the viewer's own invitation" do
    everyone = AuthorizationMatrix::PERSONAS - %i[signed_out]

    role_matrix(interface: :web, personas: everyone, allowed: everyone, authorizes: ->(_event) { [:view_invite_page?, @invite] }) do |user, _event|
      get organizer_position_invite_path(@invite = create(:organizer_position_invite, event: create(:event), user:))
    end
  end

  # Anyone else is told which account they're signed in to.
  describe "GET /invites/:id for someone else's invitation" do
    AuthorizationMatrix::PERSONAS.each do |persona|
      staff = persona.in?(%i[auditor admin])

      it "#{staff ? "allows" : "denies"} #{persona.to_s.tr("_", " ")}", **authz_world_metadata(persona) do
        event, user = authz_world
        invite = create(:organizer_position_invite, event:)
        authz_sign_in(user)

        checks = authz_checks { get organizer_position_invite_path(invite) }

        if user.nil?
          expect(response).to redirect_to(auth_users_path(return_to: organizer_position_invite_path(invite)))
        else
          expect(authz_checked?(checks, :view_invite_page?, invite)).to be(true)
          if staff
            expect(response).to have_http_status(:ok)
          else
            expect(response).to redirect_to(root_path)
            expect(flash[:error]).to start_with("This invitation was sent to a different email address.")
          end
        end
      end
    end
  end
end
