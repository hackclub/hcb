# frozen_string_literal: true

require "rails_helper"

# Some of the actions with their own `rescue Authz::NotAuthorized`. Each
# answers an Action Policy denial as it answers a Pundit one, so nothing
# changes for the visitor when a policy moves to Authz.
RSpec.describe "Actions that rescue a denial" do
  denying = Class.new(ActionPolicy::Base) do
    authorize :user, allow_nil: true

    def show? = false
  end

  # Runs the action as it will run once its policy has moved: `authorize`
  # becomes `authorize!`, and the policy denies.
  define_method(:deny_with_action_policy) do
    allow(controller).to receive(:authorize) { controller.send(:authorize!, :record, to: :show?, with: denying) }
  end

  describe EventsController, type: :controller do
    include SessionSupport

    let(:event) { create(:event, is_public: false) }

    before { create_session(create(:user), verified: true) }

    %i[pundit action_policy].each do |gem_name|
      it "says the organization can't be found (#{gem_name})" do
        deny_with_action_policy if gem_name == :action_policy

        get :show, params: { id: event.slug }

        expect(response).to redirect_to(root_path)
        expect(flash[:error]).to eq("We couldn’t find that organization!")
      end
    end
  end

  describe HcbCodesController, type: :controller do
    include SessionSupport

    let(:hcb_code) { create(:canonical_pending_transaction, event: create(:event, is_public: false)).local_hcb_code }

    before { create_session(create(:user), verified: true) }

    %i[pundit action_policy].each do |gem_name|
      it "lets a signed receipt link through (#{gem_name})" do
        deny_with_action_policy if gem_name == :action_policy

        get :attach_receipt, params: { id: hcb_code.hashid, s: hcb_code.signed_id(purpose: :receipt_upload) }

        expect(response).to have_http_status(:ok)
      end

      it "turns away a receipt link signed for another transaction (#{gem_name})" do
        deny_with_action_policy if gem_name == :action_policy
        other = create(:canonical_pending_transaction, event: hcb_code.event).local_hcb_code

        get :attach_receipt, params: { id: hcb_code.hashid, s: other.signed_id(purpose: :receipt_upload) }

        expect(response).to redirect_to(root_path)
        expect(flash[:error]).to eq("You are not authorized to perform this action.")
      end

      it "turns away a link with no signature (#{gem_name})" do
        deny_with_action_policy if gem_name == :action_policy

        get :attach_receipt, params: { id: hcb_code.hashid }

        expect(response).to redirect_to(root_path)
        expect(flash[:error]).to eq("You are not authorized to perform this action.")
      end
    end
  end

  describe WiresController, type: :controller do
    include SessionSupport

    let(:wire) { create(:wire, event: create(:event, :with_positive_balance)) }

    before do
      stub_request(:get, "https://api.column.com/institutions/DEUTDEDB")
        .to_return_json(status: 200, body: { country_code: "DE" })
      create_session(create(:user), verified: true)
    end

    %i[pundit action_policy].each do |gem_name|
      it "lets a signed tracking link through (#{gem_name})" do
        deny_with_action_policy if gem_name == :action_policy

        get :track, params: { id: wire.hashid, s: wire.signed_id(purpose: :tracking) }

        expect(response).to have_http_status(:ok)
      end

      it "turns away a tracking link with a bad signature (#{gem_name})" do
        deny_with_action_policy if gem_name == :action_policy

        get :track, params: { id: wire.hashid, s: create(:wire, event: wire.event).signed_id(purpose: :tracking) }

        expect(response).to redirect_to(root_path)
        expect(flash[:error]).to eq("You are not authorized to perform this action.")
      end
    end
  end

  describe CardGrantsController, type: :controller do
    include SessionSupport

    let(:card_grant) { create(:card_grant, event: create(:event, :with_positive_balance, plan_type: Event::Plan::HackClubAffiliate)) }

    before { create_session(create(:user), verified: true) }

    %i[pundit action_policy].each do |gem_name|
      it "asks someone else's grant to be opened with the right account (#{gem_name})" do
        deny_with_action_policy if gem_name == :action_policy

        get :show, params: { id: card_grant.hashid }

        expect(response).to redirect_to(auth_users_path(return_to: card_grant_path(card_grant), error: "unauthorised_card_grant"))
      end
    end
  end

  # These re-raise a denial ahead of a `rescue => e` that would otherwise
  # report it as a failed transfer.
  describe AdminController, type: :controller do
    include SessionSupport

    let(:disbursement) { create(:disbursement) }

    before { create_session(create(:user, :make_admin), verified: true) }

    {
      "Pundit"        => -> { raise Pundit::NotAuthorizedError },
      "Action Policy" => -> { controller.send(:authorize!, :record, to: :show?, with: denying) },
    }.each do |gem_name, deny|
      %i[disbursement_approve disbursement_reject].each do |action|
        it "answers a denial in #{action} as a denial, not a failed transfer (#{gem_name})" do
          allow(controller).to receive(:authorize) { instance_exec(&deny) }
          expect(Rails.error).not_to receive(:report)

          post action, params: { id: disbursement.id }

          expect(response).to redirect_to(root_path)
          expect(flash[:error]).to eq("You are not authorized to perform this action.")
          expect(disbursement.reload).to be_reviewing
        end
      end
    end
  end
end
