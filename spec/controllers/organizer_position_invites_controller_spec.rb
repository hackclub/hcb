# frozen_string_literal: true

require "rails_helper"

RSpec.describe OrganizerPositionInvitesController do
  include SessionSupport
  render_views

  describe "#create" do
    before do
      # This is required since sending contracts defaults to the system user email for HCB's party
      allow(User).to receive(:system_user).and_return(create(:user, email: User::SYSTEM_USER_EMAIL))
    end

    it "creates an invitation" do
      user = create(:user)
      event = create(:event, organizers: [user])

      create_session(user, verified: true)

      post(
        :create,
        params: {
          event_id: event.friendly_id,
          organizer_position_invite: {
            email: "orpheus@hackclub.com",
            role: "member",
            enable_controls: "true",
            initial_control_allowance_amount: "123.45",
          }
        }
      )

      expect(response).to redirect_to(event_team_path(event))
      expect(flash[:success]).to eq("Invite sent to orpheus@hackclub.com")

      invite = event.organizer_position_invites.last
      expect(invite.sender).to eq(user)
      expect(invite.user.email).to eq("orpheus@hackclub.com")
      expect(invite.role).to eq("member")
      expect(invite.initial_control_allowance_amount_cents).to eq(123_45)
    end

    it "supports additional params for admins" do
      user = create(:user, :make_admin)
      event = create(:event, organizers: [user])

      # `Contract` makes external requests to Airtable and
      # Docuseal which we don't want to perform in this context.
      expect(ApplicationsTable).to(
        receive(:all)
          .with(filter: include(event.id.to_s))
          .and_return([])
          .once
      )
      create_docuseal_request =
        stub_request(:post, "https://api.docuseal.co/submissions")
        .to_return(
          status: 201,
          body: [{ submission_id: "STUBBED" }].to_json,
          headers: { content_type: "application/json" }
        )
      fetch_docuseal_request =
        stub_request(:get, "https://api.docuseal.co/submissions/STUBBED")
        .to_return(
          status: 200,
          body: { submitters: [{ role: "HCB", slug: "STUBBED" }, { role: "Contract Signee", slug: "STUBBED" }, { role: "Cosigner", slug: "STUBBED" }] }.to_json,
          headers: { content_type: "application/json" }
        )

      create_session(user, verified: true)

      post(
        :create,
        params: {
          event_id: event.friendly_id,
          organizer_position_invite: {
            email: "orpheus@hackclub.com",
            role: "owner",
            enable_controls: "false",
            cosigner_email: "cosigner@hackclub.com",
            include_videos: "true",
          }
        }
      )

      expect(create_docuseal_request).to(have_been_made.once)
      expect(fetch_docuseal_request).to(have_been_made.once)

      expect(response).to redirect_to(event_team_path(event))
      expect(flash[:success]).to eq("Invite sent to orpheus@hackclub.com")

      invite = event.organizer_position_invites.last
      expect(invite.role).to eq("owner")

      contract = invite.contracts.sole

      expect(contract.party(:cosigner)&.email).to eq("cosigner@hackclub.com")
      expect(contract.include_videos).to eq(true)
      expect(contract.external_service).to eq("docuseal")
      expect(contract.external_id).to eq("STUBBED")
      expect(contract.party(:signee)&.external_id).to eq("STUBBED")
    end

    it "does not let non-admins invite owners" do
      user = create(:user)
      event = create(:event, organizers: [user])

      create_session(user, verified: true)

      expect {
        post(
          :create,
          params: {
            event_id: event.friendly_id,
            organizer_position_invite: {
              email: "orpheus@hackclub.com",
              role: "owner",
            }
          }
        )
      }.not_to change(OrganizerPositionInvite, :count)

      expect(Contract.count).to eq(0)
    end
  end

  describe "#change_position_role" do
    let(:manager) { create(:user) }
    let(:event) { create(:event, organizers: [manager]) }

    before do
      create_session(manager, verified: true)
    end

    it "lets managers change the role of a pending invite" do
      invite = create(:organizer_position_invite, event:, sender: manager, role: :member)

      post(:change_position_role, params: { id: invite.id, to: "reader" })

      expect(invite.reload.role).to eq("reader")
    end

    it "does not make anyone an owner without a contract" do
      invite = create(:organizer_position_invite, event:, sender: manager, role: :member)

      post(:change_position_role, params: { id: invite.id, to: "owner" })

      expect(invite.reload.role).to eq("member")
      expect(flash[:error]).to eq("To make someone an owner, send them a contract.")
    end

    it "does not let managers change the role of an owner invite" do
      invite = create(:organizer_position_invite, event:, sender: create(:user, :make_admin), role: :owner)

      post(:change_position_role, params: { id: invite.id, to: "reader" })

      expect(invite.reload.role).to eq("owner")
    end
  end

  describe "#show" do
    let(:invitee) { create(:user, email: "invitee@private-company.example") }
    let(:invite) { create(:organizer_position_invite, event: create(:event, name: "Secret Robotics"), user: invitee) }

    # The invite can be requested by its slug (as linked to in emails) or its id
    {
      "slug" => ->(invite) { invite.slug },
      "id"   => ->(invite) { invite.id.to_s }
    }.each do |identifier, param|
      it "doesn't reveal the invitee's email to another user when requested by #{identifier}" do
        user = create(:user, email: "someone-else@hackclub.com")
        create_session(user, verified: true)

        get(:show, params: { id: param.call(invite) })

        expect(response).to redirect_to(root_path)
        expect(flash[:error]).to include("sent to a different email address")
        expect(flash[:error]).to include("logged in as someone-else@hackclub.com")
        expect(flash[:error]).not_to include("private-company")
      end

      it "returns a signed out visitor to the URL they requested by #{identifier}" do
        get(:show, params: { id: param.call(invite) })

        expect(response).to redirect_to(auth_users_path(return_to: "/invites/#{param.call(invite)}"))
        expect(flash[:info]).to eq("Please sign in to accept this invitation.")
      end

      it "shows the invitation to the invitee when requested by #{identifier}" do
        create_session(invitee, verified: true)

        get(:show, params: { id: param.call(invite) })

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Secret Robotics")
      end
    end
  end

  describe "#change_position_role" do
    let(:event) { create(:event, name: "Secret Robotics") }
    let(:invite) { create(:organizer_position_invite, event:, role: :member) }

    it "doesn't reveal the organization to a user who can't change the role" do
      create_session(create(:user), verified: true)

      post(:change_position_role, params: { id: invite.id, to: "manager" })

      expect(response).to redirect_to(root_path)
      expect(flash[:error]).to eq("You are not authorized to perform this action.")
      expect(invite.reload.role).to eq("member")
    end

    it "changes the role for a manager" do
      manager = create(:user)
      create(:organizer_position, event:, user: manager, role: :manager)
      create_session(manager, verified: true)

      post(:change_position_role, params: { id: invite.id, to: "manager" })

      expect(response).to redirect_to(event_team_path(event))
      expect(invite.reload.role).to eq("manager")
    end

    it "returns to the team page with an error when the role is invalid" do
      manager = create(:user)
      create(:organizer_position, event:, user: manager, role: :manager)
      create_session(manager, verified: true)

      post(:change_position_role, params: { id: invite.id, to: "not_a_role" })

      expect(response).to redirect_to(event_team_path(event))
      expect(flash[:error]).to eq("Failed to change the role.")
    end
  end
end
