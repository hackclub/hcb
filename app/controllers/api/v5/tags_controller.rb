# frozen_string_literal: true

module Api
  module V5
    class TagsController < ApplicationController
      operation :index, "tags.list", scope: "tags:read", anonymous: true, paginated: true,
                                     expand: { organization: "organizations:read" }, organization: :none
      operation :show, "tags.retrieve", scope: "tags:read", anonymous: true, expand: { organization: "organizations:read" }
      operation :create, "tags.create", scope: "tags:write", confirmation: :none, rule: :update?, expand: { organization: "organizations:read" }
      operation :update, "tags.update", scope: "tags:write", confirmation: :none, rule: :update?, expand: { organization: "organizations:read" }
      operation :destroy, "tags.delete", scope: "tags:write", confirmation: :none, rule: :destroy?

      def index
        organization = find_visible!(Event, v5_params[:organization_id], param: "organization_id") if v5_params[:organization_id]
        acts_on(organization) if organization

        tags = v5_scope(Tag.all, organization:)
        tags = tags.where("tags.label ILIKE ?", "%#{Tag.sanitize_sql_like(v5_params[:search])}%") if v5_params[:search]
        @tags = paginate(tags.includes(:event))
      end

      def show
        load!(Tag)
      end

      def create
        @tag.save!
        emit_location api_v5_tag_url(@tag.public_id)
        render :show, status: :created
      end

      def update
        Tag.transaction do
          @tag.update!(v5_params.slice(:label, :color, :emoji))
          raise position_out_of_range if v5_params[:position] && !@tag.move_to(v5_params[:position])
        end
        render :show
      end

      def destroy
        @tag.destroy!
        render_deleted @tag
      end

      private

      def prepare_create
        organization = find_visible!(Event, v5_params[:organization_id], param: "organization_id")
        acts_on(organization)
        @tag = organization.tags.build(v5_params.slice(:label, :color, :emoji))
        authorize_action!(@tag)
        refuse_demo!(organization)
      end

      def validate_create = validate!(@tag)

      def prepare_update
        load!(Tag)
        refuse_demo!(@tag.event)
      end

      def prepare_destroy
        load!(Tag)
        refuse_demo!(@tag.event)
      end

      def position_out_of_range
        Api::V5::Error.validation_failed([{ param: "position", code: "out_of_range", message: "The position is past the end of the organization's tags." }])
      end

    end
  end
end
