# frozen_string_literal: true

module Api
  module V4
    class UsersController < ApplicationController
      skip_after_action :verify_authorized, only: [:available_icons, :revoke]
      before_action -> { require_admin_scope!(:read) }, only: [:show, :by_email]

      def me
        @user = authorize! current_user, to: :show?
        render :show
      end

      require_oauth2_scope "users:read", :me

      def revoke
        @current_token.update(revoked_at: Time.now)
        render json: {
          success: true,
          owner_email: current_user.email,
          key_name: @current_token.application&.name
        }
      end

      def show
        @user = User.find_by_public_id!(params[:id])
        authorize! @user
      end

      require_oauth2_scope "users:read", :show

      def by_email
        @user = User.find_by!(email: params[:email])
        authorize! @user, to: :show?
        render :show
      end

      require_oauth2_scope "user_lookup", :show, :by_email

      def available_icons
        icons = {
          frc: current_user.events.robotics_team.any?,
          admin: current_user.admin_override_pretend?,
          platinum: current_user.stripe_cards.platinum.any?,
          testflight: Flipper.enabled?(:mobile_testflight_icon, current_user),
          hackathon_grant: current_user
                           .events
                           .joins(:incoming_disbursements)
                           .where("disbursements.source_event_id = ? AND disbursements.aasm_state IN ('pending', 'in_transit', 'deposited')", EventMappingEngine::EventIds::HACKATHON_GRANT_FUND)
                           .any?,
          premium: OrganizerPosition.joins(:user)
                                    .where(event_id: current_user.events.select(:id))
                                    .merge(User.where(teenager: true).active)
                                    .group(:event_id)
                                    .having("COUNT(users.id) >= 10")
                                    .exists?
        }



        render json: icons.compact_blank
      end

    end
  end
end
