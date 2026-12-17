# frozen_string_literal: true

require "rails_helper"

RSpec.describe Authorization do
  include SessionSupport

  allowing = Class.new(ActionPolicy::Base) do
    authorize :user, allow_nil: true

    def show? = true
  end

  denying = Class.new(ActionPolicy::Base) do
    authorize :user, allow_nil: true

    def show? = false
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

      define_method(:action_policy_skipped) do
        skip_verify_authorized!
        head :ok
      end

      define_method(:forbidden) do
        raise Authz::Forbidden
      end

      define_method(:unchecked) do
        head :ok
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
        render inline: "<%= controller.authorize!(:thing, to: :show?, with: policy) %>", locals: { policy: denying }
      end
    end

    before do
      routes.draw do
        %w[action_policy_allowed action_policy_denied action_policy_denied_and_rescued action_policy_lookup action_policy_skipped forbidden unchecked
           action_policy_asked_only action_policy_lookup_rescued action_policy_unknown_rule action_policy_non_predicate_rule action_policy_denied_in_a_view].each do |action|
          get action, to: "anonymous##{action}"
          post action, to: "anonymous##{action}"
        end
      end
    end

    it "accepts Action Policy's check" do
      get :action_policy_allowed

      expect(response).to have_http_status(:ok)
    end

    it "accepts Action Policy's skip" do
      get :action_policy_skipped

      expect(response).to have_http_status(:ok)
    end

    it "still requires a check" do
      expect { get :unchecked }.to raise_error(ActionPolicy::UnauthorizedAction)
    end

    # Every kind of denial answers the same way.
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

    describe "an Action Policy denial" do
      include_examples "a web denial", :action_policy_denied
    end

    describe "a denial with no policy" do
      include_examples "a web denial", :forbidden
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

    it "never uses a policy outside Authz" do
      stub_const("EventPolicy", Class.new(allowing))
      hide_const("Authz::EventPolicy")

      expect { get :action_policy_lookup }.to raise_error(ActionPolicy::NotFound)
    end

    describe "an Action Policy denial a view raises" do
      include_examples "a web denial", :action_policy_denied_in_a_view
    end

    it "doesn't count asking allowed_to? as a check" do
      expect { get :action_policy_asked_only }.to raise_error(ActionPolicy::UnauthorizedAction)
    end

    it "doesn't count a rescued lookup failure as a check" do
      hide_const("Authz::EventPolicy")

      expect { get :action_policy_lookup_rescued }.to raise_error(ActionPolicy::UnauthorizedAction)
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
      plumbing = ActionPolicy::Controller.instance_methods.map(&:to_s) + Authorization.instance_methods.map(&:to_s)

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

      define_method(:forbidden) do
        raise Authz::Forbidden
      end

      define_method(:unchecked) do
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
        %w[action_policy_allowed action_policy_denied action_policy_denied_and_rescued action_policy_lookup forbidden unchecked
           action_policy_skipped action_policy_lookup_rescued].each do |action|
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

    describe "an Action Policy denial" do
      include_examples "a v4 denial", :action_policy_denied
    end

    describe "a denial with no policy" do
      include_examples "a v4 denial", :forbidden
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

    it "never uses a policy outside Authz" do
      stub_const("EventPolicy", Class.new(allowing))
      hide_const("Authz::EventPolicy")

      expect { get :action_policy_lookup }.to raise_error(ActionPolicy::NotFound)
    end

    it "still requires a check" do
      expect { get :unchecked }.to raise_error(ActionPolicy::UnauthorizedAction)
    end

    it "accepts Action Policy's skip" do
      get :action_policy_skipped

      expect(response).to have_http_status(:ok)
    end

    it "doesn't count a rescued lookup failure as a check" do
      hide_const("Authz::EventPolicy")

      expect { get :action_policy_lookup_rescued }.to raise_error(ActionPolicy::UnauthorizedAction)
    end

    # Public methods of a controller are actions a route can reach. Rails
    # leaves out those of ActionController::API itself, so Action Policy has to
    # be included there, not in Api::V4::ApplicationController.
    it "adds no action to a controller" do
      plumbing = ActionPolicy::Controller.instance_methods.map(&:to_s) + Authorization.instance_methods.map(&:to_s)

      expect(Api::V4::EventsController.action_methods.to_a & plumbing).to be_empty
    end
  end
end
