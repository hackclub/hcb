# frozen_string_literal: true

module Api
  module V4
    # The devices that get the current user's push notifications.
    class PushTokensController < ApplicationController
      # Only ever touches the current user's own devices
      skip_verify_authorized

      def create
        @push_token = User::PushToken.register!(token: params[:token], user: current_user, application: current_token.application)

        render "show", status: :created
      end

      require_oauth2_scope "push_tokens:write", :create

      def destroy
        current_user.push_tokens.find_by!(token: params[:token]).destroy!

        render json: { message: "Push token successfully deleted" }, status: :ok
      end

      require_oauth2_scope "push_tokens:write", :destroy

    end
  end
end
