# frozen_string_literal: true

require "rails_helper"

# Hybrid approval flow: managers can approve a request regardless of
# requester verification status, but only verified requesters are
# auto-accepted into the org. Unverified requesters get an OPI delivered
# (via OPI#after_create_commit :deliver) and must verify + accept it
# themselves — at which point the OPI#accept verification guard, the
# OrganizerPosition validation, and the canonical OPI accept controller
# converge to enforce the "no OP without verification" invariant.
RSpec.describe OrganizerPositionInvite::RequestsController, type: :controller do
  include SessionSupport

  describe "POST #approve" do
    let_it_be(:event) { create(:event) }
    let_it_be(:manager) do
      m = create(:user, verified: true)
      create(:organizer_position, user: m, event:, role: :manager)
      m
    end

    def build_request_for(requester:)
      link = event.organizer_position_invite_links.create!(creator: requester, expires_in: 0)
      OrganizerPositionInvite::Request.create!(requester:, link:)
    end

    context "when the requester is verified" do
      let_it_be(:requester) { create(:user, verified: true, email: "verified-#{SecureRandom.hex(2)}@example.invalid") }

      it "approves the request and auto-accepts the OPI (existing behavior)" do
        request_record = build_request_for(requester:)
        create_session(manager, verified: true)

        post :approve, params: { id: request_record.hashid, role: :member }

        expect(request_record.reload.aasm_state).to eq("approved")
        invite = OrganizerPositionInvite.where(event:, user: requester).last
        expect(invite&.accepted_at).to be_present, "Verified requesters should auto-accept; OPI was left pending."
        expect(OrganizerPosition.where(user: requester, event:)).to be_present
      end

      it "only enqueues the accepted email once the invite is committed" do
        request_record = build_request_for(requester:)
        create_session(manager, verified: true)
        # Specs run inside a transaction of their own.
        open_transactions = ActiveRecord::Base.connection.open_transactions
        depths = []
        allow_any_instance_of(ActionMailer::MessageDelivery).to receive(:deliver_later) { depths << ActiveRecord::Base.connection.open_transactions }

        post :approve, params: { id: request_record.hashid, role: :member }

        expect(depths).to be_present
        expect(depths).to all(eq(open_transactions))
      end
    end

    context "when approving fails part way through" do
      let(:requester) { create(:user, verified: true) }
      let!(:request_record) { build_request_for(requester:) }

      before { create_session(manager, verified: true) }

      it "leaves no invite behind when the request can't be approved" do
        request_record.deny!

        expect { post :approve, params: { id: request_record.hashid, role: :member } }.to raise_error(AASM::InvalidTransition)

        expect(OrganizerPositionInvite.where(event:, user: requester)).to be_empty
        expect(request_record.reload).to be_denied
      end

      it "leaves the request pending when the invite can't be accepted" do
        allow_any_instance_of(OrganizerPositionInvite).to receive(:accept).and_raise(ActiveRecord::RecordInvalid)

        expect { post :approve, params: { id: request_record.hashid, role: :member } }.to raise_error(ActiveRecord::RecordInvalid)

        expect(OrganizerPositionInvite.where(event:, user: requester)).to be_empty
        expect(request_record.reload).to be_pending
      end

      it "says why when the requester is already on the team" do
        create(:organizer_position, user: requester, event:)

        post :approve, params: { id: request_record.hashid, role: :member }

        expect(flash[:error]).to be_present
        expect(request_record.reload).to be_pending
      end
    end

    context "when the requester is unverified" do
      let_it_be(:requester) { create(:user, verified: false, email: "unverified-#{SecureRandom.hex(2)}@example.invalid") }

      it "approves the request, creates an OPI, but does NOT auto-accept it" do
        request_record = build_request_for(requester:)
        create_session(manager, verified: true)

        post :approve, params: { id: request_record.hashid, role: :member }

        expect(request_record.reload.aasm_state).to eq("approved")
        invite = OrganizerPositionInvite.where(event:, user: requester).last
        expect(invite).to be_present
        expect(invite.accepted_at).to be_nil,
                                      "OPI must stay pending so the unverified requester can verify + accept on their own. " \
                                      "Auto-accepting here would short-circuit the verification gate."
        expect(OrganizerPosition.where(user: requester, event:)).to be_empty
      end
    end
  end
end
