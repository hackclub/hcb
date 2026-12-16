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

    describe "with the 404 flag on, in a controller that didn't opt in" do
      before { Flipper.enable(ApplicationController::REFUSAL_NOT_FOUND_FLAG) }

      include_examples "a web denial", :action_policy_denied
    end

    it "counts a denial the action rescues as a check" do
      get :action_policy_denied_and_rescued

      expect(response).to have_http_status(:accepted)
    end

    it "finds a record's top-level policy" do
      stub_const("EventPolicy", Class.new(allowing))

      get :action_policy_lookup

      expect(response).to have_http_status(:ok)
    end

    describe "an Action Policy denial a view raises" do
      include_examples "a web denial", :action_policy_denied_in_a_view
    end

    it "doesn't count asking allowed_to? as a check" do
      expect { get :action_policy_asked_only }.to raise_error(ActionPolicy::UnauthorizedAction)
    end

    it "doesn't count a rescued lookup failure as a check" do
      hide_const("EventPolicy")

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

  describe "a controller that answers refusals with a 404", type: :controller do
    controller(ApplicationController) do
      skip_before_action :signed_in_user
      refuse_with_not_found except: :kept_denied

      define_method(:denied) do
        authorize! :thing, to: :show?, with: denying
        head :ok
      end

      define_method(:forbidden) do
        raise Authz::Forbidden
      end

      define_method(:kept_denied) do
        authorize! :thing, to: :show?, with: denying
        head :ok
      end

      define_method(:missing) do
        skip_verify_authorized!
        Event.find(0)
      end
    end

    let(:user) { create(:user) }

    before do
      routes.draw do
        %w[denied forbidden kept_denied missing].each do |action|
          get action, to: "anonymous##{action}"
          post action, to: "anonymous##{action}"
        end
      end
    end

    it "keeps today's answer with the flag off" do
      create_session(user, verified: true)
      request.env["HTTP_REFERER"] = "http://test.host/previous"

      get :denied

      expect(response).to redirect_to("http://test.host/previous")
      expect(flash[:error]).to eq("You are not authorized to perform this action.")
    end

    context "with the flag on for the user" do
      before do
        Flipper.enable(ApplicationController::REFUSAL_NOT_FOUND_FLAG, user)
        create_session(user, verified: true)
      end

      it "answers a missing record with RecordNotFound" do
        expect { get :missing }.to raise_error(ActiveRecord::RecordNotFound)
      end

      it "answers a denial the same way" do
        expect { get :denied }.to raise_error(ActiveRecord::RecordNotFound)
        expect(flash[:error]).to be_nil
      end

      it "answers a denial with no policy the same way" do
        expect { get :forbidden }.to raise_error(ActiveRecord::RecordNotFound)
      end

      it "answers a denied form submission the same way" do
        expect { post :denied }.to raise_error(ActiveRecord::RecordNotFound)
      end

      it "answers JSON and Turbo Stream requests the same way" do
        expect { get :denied, format: :json }.to raise_error(ActiveRecord::RecordNotFound)
        expect { post :denied, format: :turbo_stream }.to raise_error(ActiveRecord::RecordNotFound)
      end

      it "leaves out actions excluded with except:" do
        get :kept_denied

        expect(response).to redirect_to(root_path)
        expect(flash[:error]).to eq("You are not authorized to perform this action.")
      end
    end

    it "keeps today's answer for a user the flag isn't on for" do
      Flipper.enable(ApplicationController::REFUSAL_NOT_FOUND_FLAG, create(:user))
      create_session(user, verified: true)

      get :denied

      expect(response).to redirect_to(root_path)
      expect(flash[:error]).to eq("You are not authorized to perform this action.")
    end

    it "still sends a signed-out visitor to log in" do
      Flipper.enable(ApplicationController::REFUSAL_NOT_FOUND_FLAG)

      get :denied

      expect(response).to redirect_to(auth_users_path(return_to: "http://test.host/denied", require_reload: true))
    end

    describe "with its own answer to a missing record" do
      controller(ApplicationController) do
        skip_before_action :signed_in_user
        refuse_with_not_found

        rescue_from(ActiveRecord::RecordNotFound) { render json: { error: "Record not found" }, status: :not_found }

        define_method(:denied) do
          authorize! :thing, to: :show?, with: denying
          head :ok
        end
      end

      before { routes.draw { get "denied", to: "anonymous#denied" } }

      it "uses that answer" do
        Flipper.enable(ApplicationController::REFUSAL_NOT_FOUND_FLAG, user)
        create_session(user, verified: true)

        get :denied

        expect(response).to have_http_status(:not_found)
        expect(response.parsed_body).to eq("error" => "Record not found")
      end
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

    describe "with the web 404 flag on" do
      before { Flipper.enable(ApplicationController::REFUSAL_NOT_FOUND_FLAG) }

      include_examples "a v4 denial", :action_policy_denied
    end

    it "counts a denial the action rescues as a check" do
      get :action_policy_denied_and_rescued

      expect(response).to have_http_status(:accepted)
    end

    it "finds a record's top-level policy, not one in Api::V4 or Api::V3" do
      stub_const("EventPolicy", Class.new(allowing))
      stub_const("Api::V4::EventPolicy", Class.new(denying))
      stub_const("Api::V3::EventPolicy", Class.new(denying))

      get :action_policy_lookup

      expect(response).to have_http_status(:ok)
    end

    it "still requires a check" do
      expect { get :unchecked }.to raise_error(ActionPolicy::UnauthorizedAction)
    end

    it "accepts Action Policy's skip" do
      get :action_policy_skipped

      expect(response).to have_http_status(:ok)
    end

    it "doesn't count a rescued lookup failure as a check" do
      hide_const("EventPolicy")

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
