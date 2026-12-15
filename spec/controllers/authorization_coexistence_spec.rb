# frozen_string_literal: true

require "rails_helper"

RSpec.describe AuthorizationCoexistence do
  include SessionSupport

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

  pundit_denying = Class.new do
    def initialize(_user, _record); end

    def show? = false
  end

  # A name for the denying policy, so a view can reach it.
  denying_name = "AuthorizationCoexistenceSpecDenyingPolicy"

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

      define_method(:pundit_denied) do
        authorize :thing, :show?, policy_class: pundit_denying
        head :ok
      end

      define_method(:unchecked) do
        head :ok
      end

      define_method(:pundit_denied_and_rescued) do
        authorize :thing, :show?, policy_class: pundit_denying
        head :ok
      rescue Authz::NotAuthorized
        head :accepted
      end

      define_method(:action_policy_asked_only) do
        allowed_to?(:show?, :thing, with: allowing)
        head :ok
      end

      define_method(:action_policy_lookup_rescued) do
        authorize! Event.new, to: :show?
        head :ok
      rescue ActionPolicy::NotFound
        head :accepted
      end

      define_method(:action_policy_unknown_rule) do
        authorize! :thing, to: :shwo?, with: allowing
        head :ok
      end

      define_method(:action_policy_non_predicate_rule) do
        authorize! :thing, to: :show, with: allowing
        head :ok
      end

      define_method(:action_policy_denied_in_a_view) do
        authorize! :thing, to: :show?, with: allowing
        render inline: "<%= controller.send(:authorize!, :thing, to: :show?, with: #{denying_name}) %>"
      end

      define_method(:pundit_denied_in_a_view) do
        authorize :thing, :show?, policy_class: pundit_allowing
        render inline: "<%= raise Pundit::NotAuthorizedError %>"
      end
    end

    before do
      stub_const(denying_name, denying)

      routes.draw do
        %w[action_policy_allowed action_policy_denied action_policy_denied_and_rescued action_policy_lookup pundit_allowed action_policy_skipped pundit_skipped unchecked
           pundit_denied pundit_denied_and_rescued action_policy_asked_only action_policy_lookup_rescued action_policy_unknown_rule action_policy_non_predicate_rule action_policy_denied_in_a_view pundit_denied_in_a_view].each do |action|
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

    # Run against both gems, so their denials can't drift apart.
    shared_examples "a web denial" do |action|
      it "sends a signed-out visitor to log in" do
        get action

        expect(response).to redirect_to(auth_users_path(return_to: "http://test.host/#{action}", require_reload: true))
        expect(flash[:error]).to eq("You are not authorized to perform this action.")
      end

      it "sends a signed-in user back where they came from" do
        create_session(create(:user), verified: true)
        request.env["HTTP_REFERER"] = "http://test.host/previous"

        get action

        expect(response).to redirect_to("http://test.host/previous")
        expect(flash[:error]).to eq("You are not authorized to perform this action.")
      end

      it "sends a denied form submission back" do
        post action

        expect(response).to redirect_to(root_path)
        expect(flash[:error]).to eq("You are not authorized to perform this action.")
      end
    end

    describe "a Pundit denial" do
      include_examples "a web denial", :pundit_denied
    end

    describe "an Action Policy denial" do
      include_examples "a web denial", :action_policy_denied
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

    describe "a denial a view raises" do
      { "Pundit" => :pundit_denied_in_a_view, "Action Policy" => :action_policy_denied_in_a_view }.each do |gem_name, action|
        it "is handled like any other denial (#{gem_name})" do
          get action

          expect(response).to redirect_to(auth_users_path(return_to: "http://test.host/#{action}", require_reload: true))
          expect(flash[:error]).to eq("You are not authorized to perform this action.")
        end
      end
    end

    it "counts a Pundit denial the action rescues as a check, as before" do
      get :pundit_denied_and_rescued

      expect(response).to have_http_status(:accepted)
    end

    it "doesn't count asking allowed_to? as a check" do
      expect { get :action_policy_asked_only }.to raise_error(Pundit::AuthorizationNotPerformedError)
    end

    it "doesn't count a rescued lookup failure as a check" do
      hide_const("Authz::EventPolicy")

      expect { get :action_policy_lookup_rescued }.to raise_error(Pundit::AuthorizationNotPerformedError)
    end

    it "never allows a misspelled rule" do
      get :action_policy_unknown_rule

      expect(response).to redirect_to(auth_users_path(return_to: "http://test.host/action_policy_unknown_rule", require_reload: true))
    end

    it "raises for a rule name without ?" do
      expect { get :action_policy_non_predicate_rule }.to raise_error(ActionPolicy::NonPredicateRule)
    end

    it "passes the signed-in user to Action Policy" do
      user = create(:user)
      allow(controller).to receive(:current_user).and_return(user)

      expect(controller.authorization_context).to eq(user:)
    end

    it "adds no action to a controller" do
      plumbing = ActionPolicy::Controller.instance_methods.map(&:to_s) + AuthorizationCoexistence.instance_methods.map(&:to_s)

      expect(EventsController.action_methods.to_a & plumbing).to be_empty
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

      define_method(:pundit_denied) do
        authorize :thing, :show?, policy_class: pundit_denying
        head :ok
      end

      define_method(:unchecked) do
        head :ok
      end

      define_method(:pundit_skipped) do
        skip_authorization
        head :ok
      end

      define_method(:action_policy_skipped) do
        skip_verify_authorized!
        head :ok
      end

      define_method(:action_policy_lookup_rescued) do
        authorize! Event.new, to: :show?
        head :ok
      rescue ActionPolicy::NotFound
        head :accepted
      end
    end

    before do
      routes.draw do
        %w[action_policy_allowed action_policy_denied action_policy_denied_and_rescued action_policy_lookup unchecked
           pundit_denied pundit_skipped action_policy_skipped action_policy_lookup_rescued].each do |action|
          get action, to: "api/v4/application##{action}"
        end
      end
    end

    it "accepts Action Policy's check" do
      get :action_policy_allowed

      expect(response).to have_http_status(:ok)
    end

    shared_examples "a v4 denial" do |action|
      it "answers 403 not_authorized" do
        get action

        expect(response).to have_http_status(:forbidden)
        expect(response.parsed_body).to eq("error" => "not_authorized")
      end
    end

    describe "a Pundit denial" do
      include_examples "a v4 denial", :pundit_denied
    end

    describe "an Action Policy denial" do
      include_examples "a v4 denial", :action_policy_denied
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

    it "accepts Pundit's skip" do
      get :pundit_skipped

      expect(response).to have_http_status(:ok)
    end

    it "accepts Action Policy's skip" do
      get :action_policy_skipped

      expect(response).to have_http_status(:ok)
    end

    it "doesn't count a rescued lookup failure as a check" do
      hide_const("Authz::EventPolicy")

      expect { get :action_policy_lookup_rescued }.to raise_error(Pundit::AuthorizationNotPerformedError)
    end

    # Public methods of a controller are actions a route can reach. Rails
    # leaves out those of ActionController::API itself, so Action Policy has to
    # be included there, not in Api::V4::ApplicationController.
    it "adds no action to a controller" do
      plumbing = ActionPolicy::Controller.instance_methods.map(&:to_s) + AuthorizationCoexistence.instance_methods.map(&:to_s)

      expect(Api::V4::EventsController.action_methods.to_a & plumbing).to be_empty
    end
  end
end
