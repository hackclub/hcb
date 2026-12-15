# frozen_string_literal: true

require "rails_helper"

RSpec.describe AuthorizationCoexistence do
  allowing = Class.new(ActionPolicy::Base) do
    authorize :user, allow_nil: true

    def show? = true
  end

  denying = Class.new(ActionPolicy::Base) do
    authorize :user, allow_nil: true

    def show? = false
  end

  pundit_allowing = Class.new do
    def initialize(_user, _record); end

    def show? = true
  end

  describe ApplicationController, type: :controller do
    controller(ApplicationController) do
      # A page signed-out visitors can open, like the public pages.
      skip_before_action :signed_in_user

      define_method(:action_policy_allowed) do
        authorize! :thing, to: :show?, with: allowing
        head :ok
      end

      define_method(:action_policy_denied) do
        authorize! :thing, to: :show?, with: denying
        head :ok
      end

      define_method(:action_policy_denied_and_rescued) do
        authorize! :thing, to: :show?, with: denying
        head :ok
      rescue Authz::NotAuthorized
        head :accepted
      end

      define_method(:action_policy_lookup) do
        authorize! Event.new, to: :show?
        head :ok
      end

      define_method(:pundit_allowed) do
        authorize :thing, :show?, policy_class: pundit_allowing
        head :ok
      end

      define_method(:action_policy_skipped) do
        skip_verify_authorized!
        head :ok
      end

      define_method(:pundit_skipped) do
        skip_authorization
        head :ok
      end

      define_method(:unchecked) do
        head :ok
      end
    end

    before do
      routes.draw do
        %w[action_policy_allowed action_policy_denied action_policy_denied_and_rescued action_policy_lookup pundit_allowed action_policy_skipped pundit_skipped unchecked].each do |action|
          get action, to: "anonymous##{action}"
          post action, to: "anonymous##{action}"
        end
      end
    end

    it "accepts Action Policy's check" do
      get :action_policy_allowed

      expect(response).to have_http_status(:ok)
    end

    it "accepts Pundit's check" do
      get :pundit_allowed

      expect(response).to have_http_status(:ok)
    end

    it "accepts Action Policy's skip" do
      get :action_policy_skipped

      expect(response).to have_http_status(:ok)
    end

    it "accepts Pundit's skip" do
      get :pundit_skipped

      expect(response).to have_http_status(:ok)
    end

    it "still requires a check" do
      expect { get :unchecked }.to raise_error(Pundit::AuthorizationNotPerformedError)
    end

    it "sends a signed-out visitor to log in, as for a Pundit denial" do
      get :action_policy_denied

      expect(response).to redirect_to(auth_users_path(return_to: "http://test.host/action_policy_denied", require_reload: true))
      expect(flash[:error]).to eq("You are not authorized to perform this action.")
    end

    it "sends a denied form submission back, as for a Pundit denial" do
      post :action_policy_denied

      expect(response).to redirect_to(root_path)
      expect(flash[:error]).to eq("You are not authorized to perform this action.")
    end

    it "counts a denial the action rescues as a check" do
      get :action_policy_denied_and_rescued

      expect(response).to have_http_status(:accepted)
    end

    it "finds a record's policy in Authz" do
      stub_const("Authz::EventPolicy", Class.new(allowing))

      get :action_policy_lookup

      expect(response).to have_http_status(:ok)
    end

    it "never uses the record's Pundit policy" do
      expect(defined?(EventPolicy)).to be_truthy
      hide_const("Authz::EventPolicy")

      expect { get :action_policy_lookup }.to raise_error(ActionPolicy::NotFound)
    end
  end

  describe Api::V4::ApplicationController, type: :controller do
    controller(Api::V4::ApplicationController) do
      skip_before_action :authenticate!

      define_method(:action_policy_allowed) do
        authorize! :thing, to: :show?, with: allowing
        head :ok
      end

      define_method(:action_policy_denied) do
        authorize! :thing, to: :show?, with: denying
        head :ok
      end

      define_method(:action_policy_denied_and_rescued) do
        authorize! :thing, to: :show?, with: denying
        head :ok
      rescue Authz::NotAuthorized
        head :accepted
      end

      define_method(:action_policy_lookup) do
        authorize! Event.new, to: :show?
        head :ok
      end

      define_method(:unchecked) do
        head :ok
      end
    end

    before do
      routes.draw do
        %w[action_policy_allowed action_policy_denied action_policy_denied_and_rescued action_policy_lookup unchecked].each do |action|
          get action, to: "api/v4/application##{action}"
        end
      end
    end

    it "accepts Action Policy's check" do
      get :action_policy_allowed

      expect(response).to have_http_status(:ok)
    end

    it "answers an Action Policy denial like a Pundit one" do
      get :action_policy_denied

      expect(response).to have_http_status(:forbidden)
      expect(response.parsed_body).to eq("error" => "not_authorized")
    end

    it "counts a denial the action rescues as a check" do
      get :action_policy_denied_and_rescued

      expect(response).to have_http_status(:accepted)
    end

    it "finds a record's policy in Authz" do
      stub_const("Authz::EventPolicy", Class.new(allowing))

      get :action_policy_lookup

      expect(response).to have_http_status(:ok)
    end

    it "never uses the record's Pundit policy" do
      expect(defined?(EventPolicy)).to be_truthy
      hide_const("Authz::EventPolicy")

      expect { get :action_policy_lookup }.to raise_error(ActionPolicy::NotFound)
    end

    it "still requires a check" do
      expect { get :unchecked }.to raise_error(Pundit::AuthorizationNotPerformedError)
    end
  end
end
