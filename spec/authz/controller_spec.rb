# frozen_string_literal: true

require "rails_helper"

# Policies as controllers reach them: who the policy sees, which token
# scopes count, and what a request remembers between checks.
RSpec.describe "Policies in controllers" do
  include SessionSupport

  policy = Class.new(ApplicationPolicy) do
    def self.name = "TestPolicy"

    def staff_read? = staff?(:read)
    def staff_write? = staff?(:write)
    def create? = member?
    def show? = !record.financially_frozen?
  end

  describe ApplicationController, type: :controller do
    controller(ApplicationController) do
      skip_before_action :signed_in_user

      define_method(:staff) do
        skip_verify_authorized!
        render json: %i[staff_read? staff_write?].index_with { allowed_to?(it, :thing, with: policy) }
      end

      define_method(:superadmin) do
        skip_verify_authorized!
        render json: allowed_to?(:superadmin?, :thing, with: policy)
      end

      # One answer per org, each for a record that isn't saved yet.
      define_method(:new_records) do
        skip_verify_authorized!
        render json: params[:ids].map { allowed_to?(:create?, Event.find(it).check_deposits.build, with: policy) }
      end

      define_method(:changed_record) do
        skip_verify_authorized!
        event = Event.find(params[:id])
        before = allowed_to?(:show?, event, with: policy)
        event.financially_frozen = true
        render json: [before, allowed_to?(:show?, event, with: policy)]
      end

      # Signs someone in partway through, as logins do.
      define_method(:sign_in_then_ask) do
        skip_verify_authorized!
        create_session(user: User.find(params[:id]), verified: true)
        render json: allowed_to?(:staff_read?, :thing, with: policy)
      end

      # authorize! and allowance_to skip `apply` and go straight to apply_r.
      define_method(:changed_record_authorize) do
        event = Event.find(params[:id])
        authorize! event, to: :show?, with: policy
        before = allowance_to(:show?, event, with: policy).value
        event.financially_frozen = true
        after = allowance_to(:show?, event, with: policy).value
        authorize! event, to: :show?, with: policy
        render json: [before, after, "authorized"]
      rescue ActionPolicy::Unauthorized
        render json: [before, after, "unauthorized"]
      end
    end

    before do
      routes.draw do
        %w[staff superadmin new_records changed_record changed_record_authorize sign_in_then_ask].each { get it, to: "anonymous##{it}" }
      end
    end

    def staff_answers(user)
      create_session(user, verified: true) if user
      get :staff
      response.parsed_body.symbolize_keys
    end

    it "gives a signed-out visitor no staff access" do
      expect(staff_answers(nil)).to eq(staff_read?: false, staff_write?: false)
    end

    it "gives an admin staff access with no token involved" do
      expect(staff_answers(create(:user, :make_admin))).to eq(staff_read?: true, staff_write?: true)
    end

    it "gives an auditor staff read only" do
      expect(staff_answers(create(:user, :make_auditor))).to eq(staff_read?: true, staff_write?: false)
    end

    it "honours \"pretend not to be admin\"" do
      expect(staff_answers(create(:user, :make_admin, pretend_is_not_admin: true))).to eq(staff_read?: false, staff_write?: false)
    end

    describe "the signed-in session" do
      let(:superadmin) { create(:user, access_level: :superadmin) }

      it "reaches policies, so a superadmin on their own session is one" do
        create_session(superadmin, verified: true)
        get :superadmin

        expect(response.parsed_body).to be(true)
      end

      it "reaches policies, so an admin impersonating a superadmin isn't one" do
        create_session(superadmin, verified: true).update!(impersonated_by: create(:user, :make_admin))
        get :superadmin

        expect(response.parsed_body).to be(false)
      end
    end

    it "answers for each unsaved record, not for the first one of its kind" do
      mine = create(:event)
      theirs = create(:event)
      create_session(create(:organizer_position, event: mine, role: :manager).user, verified: true)

      get :new_records, params: { ids: [mine.id, theirs.id] }
      expect(response.parsed_body).to eq([true, false])

      get :new_records, params: { ids: [theirs.id, mine.id] }
      expect(response.parsed_body).to eq([false, true])
    end

    # The checks every request runs before the action (MiniProfiler's) mustn't
    # fix who the policy sees.
    it "asks about the user the request signed in" do
      get :sign_in_then_ask, params: { id: create(:user, :make_auditor).id }

      expect(response.parsed_body).to be(true)
    end

    it "asks the rule again after the record changes" do
      get :changed_record, params: { id: create(:event).id }

      expect(response.parsed_body).to eq([true, false])
    end

    it "asks again after the record changes through authorize! and allowance_to too" do
      get :changed_record_authorize, params: { id: create(:event).id }

      expect(response.parsed_body).to eq([true, false, "unauthorized"])
    end

    it "asks again with Action Policy's per-thread cache on, as outside tests" do
      ActionPolicy::PerThreadCache.enabled = true

      get :changed_record, params: { id: create(:event).id }

      expect(response.parsed_body).to eq([true, false])
    ensure
      ActionPolicy::PerThreadCache.enabled = false
      ActionPolicy::PerThreadCache.clear_all
    end
  end

  describe Api::V4::ApplicationController, type: :controller do
    controller(Api::V4::ApplicationController) do
      define_method(:staff) do
        skip_verify_authorized!
        render json: %i[staff_read? staff_write?].index_with { allowed_to?(it, :thing, with: policy) }
      end

      define_method(:superadmin) do
        skip_verify_authorized!
        render json: allowed_to?(:superadmin?, :thing, with: policy)
      end

      private

      define_method(:admin_scope_resource) { params[:resource] }
    end

    before do
      routes.draw do
        get "staff", to: "api/v4/application#staff"
        get "superadmin", to: "api/v4/application#superadmin"
      end
    end

    def staff_answers(user, scopes, resource: nil)
      request.headers["Authorization"] = "Bearer #{create(:api_token, user:, scopes:).token}"
      get :staff, params: { resource: }.compact
      response.parsed_body.symbolize_keys
    end

    let(:admin) { create(:user, :make_admin) }

    it "gives an admin no staff access without an admin token scope" do
      expect(staff_answers(admin, "")).to eq(staff_read?: false, staff_write?: false)
      expect(staff_answers(admin, "read write")).to eq(staff_read?: false, staff_write?: false)
    end

    it "matches each admin scope to its own level" do
      expect(staff_answers(admin, "admin:read")).to eq(staff_read?: true, staff_write?: false)
      expect(staff_answers(admin, "admin:write")).to eq(staff_read?: false, staff_write?: true)
      expect(staff_answers(admin, "admin:read admin:write")).to eq(staff_read?: true, staff_write?: true)
    end

    it "counts a resource scope in that resource's controller only" do
      expect(staff_answers(admin, "admin:comments:read", resource: "comments")).to eq(staff_read?: true, staff_write?: false)
      expect(staff_answers(admin, "admin:comments:write", resource: "comments")).to eq(staff_read?: false, staff_write?: true)
      expect(staff_answers(admin, "admin:comments:read admin:comments:write", resource: "cards")).to eq(staff_read?: false, staff_write?: false)
      expect(staff_answers(admin, "admin:comments:read admin:comments:write")).to eq(staff_read?: false, staff_write?: false)
    end

    it "never lets a scope stand in for the role" do
      expect(staff_answers(create(:user), "admin:read admin:write")).to eq(staff_read?: false, staff_write?: false)
      expect(staff_answers(create(:user, :make_auditor), "admin:read admin:write")).to eq(staff_read?: true, staff_write?: false)
    end

    it "ignores \"pretend not to be admin\"" do
      admin.update!(pretend_is_not_admin: true)

      expect(staff_answers(admin, "admin:read admin:write")).to eq(staff_read?: true, staff_write?: true)
      expect(staff_answers(admin, "")).to eq(staff_read?: false, staff_write?: false)
    end

    it "has no session to pass, so no one is a superadmin" do
      superadmin = create(:user, access_level: :superadmin)
      request.headers["Authorization"] = "Bearer #{create(:api_token, user: superadmin, scopes: "read write admin:read admin:write").token}"
      get :superadmin

      expect(response.parsed_body).to be(false)
    end

    it "agrees with can_admin?, the controllers' own gate" do
      [admin, create(:user, :make_admin, pretend_is_not_admin: true), create(:user, :make_auditor), create(:user)].each do |user|
        ["", "admin:read", "admin:write", "admin:read admin:write", "admin:comments:read"].each do |scopes|
          answers = staff_answers(user, scopes)

          expect(answers).to eq(staff_read?: controller.can_admin?(:read), staff_write?: controller.can_admin?(:write))
        end
      end
    end
  end
end
