# frozen_string_literal: true

# A small resource that uses every feature of the v5 API's shared code, so its
# specs don't depend on a real one. Only specs define it: its routes are only
# drawn in the test environment, and its table only exists in the test database.
class ApiV5Fixture < ApplicationRecord
  include Hashid::Rails
  include PublicIdentifiable
  include ApiIdempotent
  include ApiEventEmitting
  set_public_id_prefix :fix
  emits_api_events as: "fixture", organization: :event, watch: %i[name status]

  belongs_to :event
  belongs_to :user, optional: true
  validates :name, uniqueness: { scope: :event_id }

  def active? = status == "active"
  def archived? = status == "archived"
  def may_archive? = name != "stuck"
  def api_status = status

end

class ApiV5FixturePolicy < ApplicationPolicy
  admin_resource :fixtures

  public_field :event_id, :name, :amount_cents, :status, :created_at, :user_id
  sensitive :account_number, with: :view_account_number?, scope: "payment_details:read"

  def show? = reader? || own?
  def api_show? = show? || record.event.publicly_visible?
  def create? = member?
  def archive? = manager?
  def view_account_number? = manager?

  relation_scope do |relation|
    next relation.none if user.nil?

    mine = relation.where(user_id: user.id)
    mine = mine.where(event_id: api.allowed_event_ids.to_a) if api&.organization_limited?
    relation.where(event_id: Authz::Membership.event_ids_with_role(user, :reader, within: api&.allowed_event_ids)).or(mine)
  end

  relation_scope(:public) do |relation, organization:|
    organization.publicly_visible? ? relation.where(event_id: organization.id) : relation.none
  end

  private

  def own? = user.present? && record.user_id == user.id

end

module Api
  module V5
    class FixturesController < ApplicationController
      operation :index, "fixtures.list", scope: "tags:read", anonymous: true, paginated: true, sortable: true, organization: :none,
                                         expand: { organization: "organizations:read" }
      operation :show, "fixtures.retrieve", scope: "tags:read", anonymous: true, expand: { organization: "organizations:read" }
      operation :create, "fixtures.create", scope: "tags:write", confirmation: :none
      operation :pay, "fixtures.pay", scope: "transfers:write", confirmation: :required, rule: :create?, idempotency: :required, idempotency_resource: "ApiV5Fixture",
                                      payment_amount: :pay_amount_cents
      operation :archive, "fixtures.archive", scope: "tags:write", confirmation: :required, rule: :archive?, state: :may_archive?, noop_if: :archived?

      def index
        organization = find_visible!(Event, v5_params[:organization_id], param: "organization_id") if v5_params[:organization_id]
        acts_on(organization) if organization
        fixtures = v5_scope(ApiV5Fixture.all, organization:)
        fixtures = fixtures.where(name: v5_params[:names]) if v5_params[:names]
        @fixtures = paginate(fixtures.includes(:event, :user))
        render "api/v5/fixtures/index"
      end

      def show
        load!(ApiV5Fixture)
        render "api/v5/fixtures/show"
      end

      def create
        @fixture.save!
        render "api/v5/fixtures/show", status: :created
      end

      def pay = create

      def archive
        @fixture.update!(status: "archived")
        render "api/v5/fixtures/show"
      end

      private

      def prepare_create(**attributes)
        organization = find_visible!(Event, v5_params[:organization_id], param: "organization_id")
        acts_on(organization)
        @fixture = ApiV5Fixture.new(event: organization, status: "active", user: current_user, **v5_params.slice(:name, :amount_cents), **attributes)
        authorize_action!(@fixture)
      end

      def validate_create = validate!(@fixture)
      def prepare_pay = prepare_create(**(idempotency_key ? idempotency_attributes : {}))
      def validate_pay = validate_create
      def pay_amount_cents = @fixture.amount_cents
      def confirmation_summary_pay = "Pay #{@fixture.name}"
      def prepare_archive = load!(ApiV5Fixture)
      def validate_archive = nil
      def confirmation_summary_archive = "Archive #{@fixture.name}"
      def confirmation_context_archive = { id: @fixture.name }

    end
  end
end

module V5FixtureTable
  def self.create
    connection = ActiveRecord::Base.connection
    connection.create_table(:api_v5_fixtures, if_not_exists: true) do |t|
      t.bigint :event_id
      t.bigint :user_id
      t.string :name
      t.bigint :amount_cents
      t.string :status
      t.string :account_number
      t.string :idempotency_key
      t.bigint :api_authorization_id
      t.timestamps
      t.index [:api_authorization_id, :idempotency_key], unique: true
    end
    ApiV5Fixture.reset_column_information
  end
end

Api::V5::Openapi::Loader.extra_directories << Rails.root.join("spec/fixtures/api/v5")
Api::V5::Openapi::Loader.reset!
Api::V5::OperationRegistry.reset!
Api::V5::ApplicationController.prepend_view_path(Rails.root.join("spec/fixtures/views"))
V5FixtureTable.create
