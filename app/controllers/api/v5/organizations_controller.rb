# frozen_string_literal: true

module Api
  module V5
    class OrganizationsController < ApplicationController
      require_access :show, scope: "organizations:read", anonymous: true

      def show
        organization = Event.find_by_public_id!(params[:id])
        raise ActiveRecord::RecordNotFound unless policy(organization).view_transparency_resource?

        render json: Representation.organization(organization)
      end

      private

      def pundit_user
        policy_actor(resource: "organizations", operation: "read")
      end

    end
  end
end
