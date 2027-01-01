# frozen_string_literal: true

require "rails_helper"

RSpec.describe Api::V5::ApplicationController, type: :controller do
  # `perform` stands in for whatever an action does
  controller(described_class) do
    def index
      skip_verify_authorized!
      perform
      head :ok unless performed?
    end

    def create = index

    private

    def perform = nil
    def param_names = { full_name: "name", index_users_on_email: "email" }
  end

  # What `operation` declares for the action of a real controller
  before do
    operation = Api::V5::Operation.new(described_class, :index, "token.retrieve", scope: :none, anonymous: true, organization: :none)
    operation.apply_route!(method: "GET", path_template: "/api/v5/token")
    allow(Api::V5::OperationRegistry).to receive(:for).and_return(operation)
    allow(controller).to receive(:authenticate!)
  end

  def perform(&)
    allow(controller).to receive(:perform, &)
  end

  def raising(exception, **params)
    perform do
      controller.instance_variable_set(:@v5_params, params)
      raise exception
    end
    post :create, params:, as: :json
    response
  end

  describe "the order of checks" do
    it "is fixed" do
      callbacks = described_class._process_action_callbacks.map { |callback| [callback.kind, callback.filter] }
      names = callbacks.map(&:last)

      expect(callbacks.drop(names.index(:assign_request_context))).to eq(
        [
          [:before, :assign_request_context],
          [:before, :authenticate!],
          [:before, :rate_limit!],
          [:before, :enforce_scope!],
          [:before, :parse_and_validate_request!],
          [:before, :set_paper_trail_whodunnit],
          [:before, :prepare_operation!],
          [:before, :idempotency_replay!],
          [:before, :validate_operation!],
          [:before, :enforce_payment_limit!],
          [:before, :require_confirmation!],
          [:around, :record_idempotent_result],
          [:after, :verify_authorized],
          [:after, :verify_list_scoped],
        ]
      )
    end

    it "runs the action" do
      get :index

      expect(response).to have_http_status(:ok)
    end

    it "fails an action that never checks authorization, without its response" do
      allow(Rails.env).to receive(:test?).and_return(false)
      allow(controller).to receive(:skip_verify_authorized!)
      perform { controller.render plain: "secret" }

      get :index

      expect(response).to be_v5_error(500, "internal_error")
      expect(response.body).not_to include("secret")
    end
  end

  describe "the response headers" do
    def cache_headers = response.headers.values_at("Vary", "Cache-Control")

    it "lets only anonymous responses be stored" do
      get :index
      expect(cache_headers).to eq(["Authorization", "public, no-cache"])

      request.headers["Authorization"] = "Bearer token"
      get :index
      expect(cache_headers).to eq(["Authorization", "private, no-store"])
    end

    it "are on errors too" do
      request.headers["Authorization"] = "Bearer token"
      raising(Api::V5::Error.not_found)

      expect(cache_headers).to eq(["Authorization", "private, no-store"])
    end

    it "keep what Vary already has" do
      perform { controller.response.headers["Vary"] = "Accept" }
      get :index

      expect(response.headers["Vary"]).to eq("Accept, Authorization")
    end
  end

  describe "the transport" do
    it "is http, and drops MCP keys that don't come from the dispatcher" do
      request.env.merge!("hcb.api.transport" => :mcp, "hcb.api.confirmation_id" => "cnf_1", "hcb.api.origin" => Object.new)
      transport = nil
      perform { transport = Current.api_transport }

      get :index

      expect(transport).to eq(:http)
      expect(request.env.keys.grep(/\Ahcb\.api\./)).to be_empty
    end

    it "is mcp for a request the dispatcher built" do
      request.env.merge!("hcb.api.transport" => :mcp, "hcb.api.tool" => "a_tool", "hcb.api.origin" => Api::V5::InternalRequest::ORIGIN)
      transport = nil
      perform { transport = Current.api_transport }

      get :index

      expect(transport).to eq(:mcp)
      expect(request.env["hcb.api.tool"]).to eq("a_tool")
    end
  end

  describe "errors" do
    it "renders an Api::V5::Error as it was built" do
      error = Api::V5::Error.new(403, "insufficient_scope", "This token needs another scope.", required_scope: "tags:write")

      expect(raising(error)).to be_v5_error(403, "insufficient_scope")
      expect(response.parsed_body["error"]["required_scope"]).to eq("tags:write")
    end

    it "renders a missing record as not_found" do
      expect(raising(ActiveRecord::RecordNotFound.new("Couldn't find User"))).to be_v5_error(404, "not_found")
      expect(response.body).not_to include("User")

      expect(raising(Api::V5::Error.not_found(param: "organization_id"))).to be_v5_error(404, "not_found", param: "organization_id")
    end

    it "renders a denial as not_authorized" do
      expect(raising(Authz::Forbidden.new)).to be_v5_error(403, "not_authorized")
      expect(raising(ActionPolicy::Unauthorized.new(EventPolicy.allocate, :show?))).to be_v5_error(403, "not_authorized")
    end

    it "renders an unreadable request as invalid_request" do
      expect(raising(ActionController::BadRequest.new("internals"))).to be_v5_error(400, "invalid_request")
      expect(raising(ActionDispatch::Http::Parameters::ParseError.new("internals"))).to be_v5_error(400, "invalid_request")
      expect(response.body).not_to include("internals")
    end

    it "names a missing parameter" do
      expect(raising(ActionController::ParameterMissing.new(:label))).to be_v5_error(400, "invalid_request", param: "label")
    end

    it "renders a dependency that's down as service_unavailable, and reports it" do
      allow(Rails.error).to receive(:report)

      [
        ActiveRecord::ConnectionNotEstablished.new,
        Redis::CannotConnectError.new,
        Api::V5::Unavailable.new,
        Stripe::APIConnectionError.new,
      ].each do |exception|
        expect(raising(exception)).to be_v5_error(503, "service_unavailable")
        expect(Rails.error).to have_received(:report).with(exception)
      end
    end

    it "renders a provider's refusal as provider_declined, and doesn't report it" do
      allow(Rails.error).to receive(:report)

      expect(raising(Stripe::CardError.new("Declined", nil))).to be_v5_error(422, "provider_declined")
      expect(Rails.error).not_to have_received(:report)
    end

    it "reports a request the provider calls invalid, since that can be our bug" do
      allow(Rails.error).to receive(:report)
      exception = Stripe::InvalidRequestError.new("Missing required param: amount", "amount")

      expect(raising(exception)).to be_v5_error(422, "provider_declined")
      expect(Rails.error).to have_received(:report).with(exception)
    end

    it "renders anything else as internal_error and reports it, but raises in the test environment" do
      exception = RuntimeError.new("PG::Secret")
      expect { raising(exception) }.to raise_error(exception)

      allow(Rails.env).to receive(:test?).and_return(false)
      allow(Rails.error).to receive(:report)

      expect(raising(exception)).to be_v5_error(500, "internal_error")
      expect(response.body).not_to include("PG::Secret")
      expect(Rails.error).to have_received(:report).with(exception)
    end

    describe "an invalid transition" do
      let(:model) do
        Class.new do
          include AASM

          aasm do
            state :draft, initial: true
            state :sent
            event(:resend) { transitions from: :sent, to: :sent }
          end
        end
      end

      it "is invalid_state, without the model's own state" do
        perform { model.new.resend! }
        post :create

        expect(response).to be_v5_error(422, "invalid_state")
        expect(response.body).not_to include("draft")
      end

      it "has the record's public status if there is one" do
        model.define_method(:api_status) { "in_review" }
        perform { model.new.resend! }
        post :create

        expect(response).to be_v5_error(422, "invalid_state")
        expect(response.parsed_body["error"]["status"]).to eq("in_review")
      end
    end

    describe "a failed validation" do
      let(:record) { User.new }

      def failing(*errors, **params)
        errors.each { |attribute, type, options| record.errors.add(attribute, type, **options.to_h) }
        raising(ActiveRecord::RecordInvalid.new(record), **params)
      end

      it "names the parameter as the caller sent it" do
        expect(failing([:email, :invalid], email: "nope")).to be_v5_error(422, "validation_failed", param: "email")
        expect(response.parsed_body["error"]["message"]).to eq("Email is invalid.")
      end

      it "uses the public name of a renamed attribute" do
        expect(failing([:full_name, :blank])).to be_v5_error(422, "validation_failed", param: "name")
        expect(response.parsed_body["error"]["message"]).to eq("Name can't be blank.")
      end

      it "doesn't name an attribute with no public name" do
        expect(failing([:slug, :invalid])).to be_v5_error(422, "validation_failed")
      end

      it "lists every parameter when there are several" do
        failing(
          [:full_name, :blank], [:email, :taken], [:phone_number, :too_long, { count: 5 }], [:birthday, :less_than, { count: 5, value: 9 }],
          [:teenager, :inclusion, { value: 3 }], [:preferred_name, :inclusion, { value: "x" }],
          email: "a", phone_number: "b", birthday: 9, teenager: 3, preferred_name: "x"
        )

        expect(response).to be_v5_error(422, "validation_failed", param: "name")
        expect(response.parsed_body["error"]["errors"].map { it.values_at("param", "code") }).to eq(
          [["name", "missing"], ["email", "already_exists"], ["phone_number", "too_long"], ["birthday", "out_of_range"],
           ["teenager", "out_of_range"], ["preferred_name", "invalid"]]
        )
      end

      it "covers models that aren't in the database" do
        record.errors.add(:full_name, :blank)

        expect(raising(ActiveModel::ValidationError.new(record))).to be_v5_error(422, "validation_failed", param: "name")
      end

      it "copes with an exception that has no record" do
        expect(raising(ActiveRecord::RecordInvalid.new)).to be_v5_error(422, "validation_failed")
      end
    end

    describe "a unique index conflict" do
      def conflict_on(index)
        result = instance_double(PG::Result)
        allow(result).to receive(:error_field).with(PG::Result::PG_DIAG_CONSTRAINT_NAME).and_return(index)
        cause = PG::UniqueViolation.new
        allow(cause).to receive(:result).and_return(result)

        ActiveRecord::RecordNotUnique.new("duplicate key").tap { |exception| allow(exception).to receive(:cause).and_return(cause) }
      end

      it "names the parameter the controller maps the index to" do
        expect(raising(conflict_on("index_users_on_email"))).to be_v5_error(422, "validation_failed", param: "email")
      end

      it "is an unexpected error otherwise" do
        exception = conflict_on("index_users_on_slug")

        expect { raising(exception) }.to raise_error(exception)
      end
    end
  end
end
