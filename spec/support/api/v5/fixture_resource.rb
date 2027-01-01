# frozen_string_literal: true

# A small resource that uses every feature of the v5 API's shared code, so its
# specs don't depend on a real one. Only specs have it: its routes are added
# below, and its documentation is in spec/fixtures/api/v5.
module Api
  module V5
    class FixturesController < ApplicationController
      operation :index, "fixtures.list", scope: "tags:read", anonymous: true, paginated: true, sortable: true, organization: :none
      operation :show, "fixtures.retrieve", scope: "tags:read", anonymous: true, expand: { parent: "tags:read", organization: "organizations:read" }
      operation :create, "fixtures.create", scope: "tags:write", confirmation: :none
      operation :pay, "fixtures.pay", scope: "transfers:write", confirmation: :required, rule: :create?, idempotency: :required,
                                      idempotency_resource: "ApiV5Fixture", payment_amount: :pay_amount_cents
      operation :archive, "fixtures.archive", scope: "tags:write", confirmation: :required, rule: :archive?, state: :may_archive?, noop_if: :archived?

      # Specs look at what the actions were given
      cattr_accessor :received

      def index
        answer({ data: [], has_more: false, next_cursor: nil })
      end

      def show = answer(fixture(id: params[:id]))
      def create = answer(fixture(**v5_params.slice(:name, :amount_cents)), status: :created)
      def pay = create
      def archive = answer(fixture(id: params[:id], status: "archived"))

      private

      def answer(body, status: :ok)
        skip_verify_authorized!
        self.class.received = v5_params
        render json: body, status:
      end

      def fixture(**) = { id: "fix_1", object: "fixture", organization_id: "org_1", name: "one", amount_cents: 1, status: "active", created_at: Time.current, ** }

    end
  end
end

Rails.application.routes.prepend do
  namespace :api do
    namespace :v5, defaults: { format: :json } do
      resources :fixtures, only: [:index, :show, :create] do
        collection { post :pay }
        member { post :archive }
      end
    end
  end
end
Rails.application.reload_routes!

Api::V5::Openapi::Loader.extra_directories << Rails.root.join("spec/fixtures/api/v5")
Api::V5::Openapi::Loader.reset!
Api::V5::OperationRegistry.reset!
