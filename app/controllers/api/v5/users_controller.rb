# frozen_string_literal: true

module Api
  module V5
    class UsersController < ApplicationController
      operation :index, "users.list", scope: "users:read", paginated: true, organization: :none
      operation :show, "users.retrieve", scope: "users:read", anonymous: true, organization: :none

      # Never says whether an address has an account. The list scope holds only
      # people whose address the caller sees anyway, and this is one query of it.
      def index
        users = v5_scope(User.all).where(email: v5_params[:email].strip.downcase)
        @users = paginate(users.with_attached_profile_picture, order: [[:id, :desc]])
      end

      def show
        return load!(User) unless params[:id] == "me"
        raise Api::V5::Error.invalid_auth if current_user.nil?

        @user = current_user
        authorize_action!(@user, to: :show?)
      end

    end
  end
end
