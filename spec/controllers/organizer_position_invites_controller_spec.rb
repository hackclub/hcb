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
      expect(flash[:success]).to eq("Invite successfully sent to orpheus@hackclub.com")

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
            role: "manager",
            enable_controls: "false",
            cosigner_email: "cosigner@hackclub.com",
            include_videos: "true",
            is_signee: "true",
          }
        }
      )

      expect(create_docuseal_request).to(have_been_made.once)
      expect(fetch_docuseal_request).to(have_been_made.once)

      expect(response).to redirect_to(event_team_path(event))
      expect(flash[:success]).to eq("Invite successfully sent to orpheus@hackclub.com")

      invite = event.organizer_position_invites.last
      expect(invite.is_signee).to eq(true)

      contract = invite.contracts.sole

      expect(contract.party(:cosigner)&.email).to eq("cosigner@hackclub.com")
      expect(contract.include_videos).to eq(true)
      expect(contract.external_service).to eq("docuseal")
      expect(contract.external_id).to eq("STUBBED")
      expect(contract.party(:signee)&.external_id).to eq("STUBBED")
    end
  end

  describe "activity" do
    around do |example|
      PublicActivity.with_tracking { example.run }
    end

    let(:manager) { create(:user) }
    let(:event) { create(:event, organizers: [manager]) }
    let(:invite) { create(:organizer_position_invite, event:, sender: manager) }

    before do
      manager.organizer_positions.find_by!(event:).update!(role: :manager)
    end

    def activity_for(key)
      PublicActivity::Activity.where(trackable: invite, key: "organizer_position_invite.#{key}").sole
    end

    it "logs accepting, owned by the invitee" do
      create_session(invite.user, verified: true)

      post(:accept, params: { organizer_position_invite_id: invite.slug })

      expect(invite.reload).to be_accepted
      expect(activity_for(:accepted)).to have_attributes(owner: invite.user, recipient: invite.user, event_id: event.id)
    end

    it "logs declining, owned by the invitee" do
      create_session(invite.user, verified: true)

      post(:reject, params: { organizer_position_invite_id: invite.slug })

      expect(invite.reload).to be_rejected
      expect(activity_for(:rejected)).to have_attributes(owner: invite.user, recipient: invite.user, event_id: event.id)
    end

    it "logs cancelling, owned by the manager" do
      create_session(manager, verified: true)

      post(:cancel, params: { organizer_position_invite_id: invite.slug })

      expect(invite.reload).to be_cancelled
      expect(activity_for(:cancelled)).to have_attributes(owner: manager, recipient: invite.user, event_id: event.id)
    end
  end
end
