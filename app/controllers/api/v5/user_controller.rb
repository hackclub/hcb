# frozen_string_literal: true

module Api
  module V5
    # The caller's own account.
    class UserController < ApplicationController
      operation :show, "user.retrieve", scope: "users:read", organization: :none
      operation :update, "user.update", scope: "users:write", confirmation: :none, rule: :update?, organization: :none
      operation :app_icons, "user.app_icons", scope: "users:read", first_party: true, organization: :none, rule: :use_first_party_helpers?,
                                              mcp: false, mcp_reason: "App icons exist only inside the HCB mobile app."
      operation :intercom_token, "user.intercom_token", scope: "users:read", secret: true, permission: false, organization: :none,
                                                        rule: :use_first_party_helpers?, mcp_reason: "Support chat tokens are only for the HCB mobile app."

      def show
        @user = current_user
        authorize_action!(@user, to: :show?)
        render "api/v5/users/show"
      end

      def update
        User.transaction do
          if v5_params.key?(:avatar_upload_id)
            id = v5_params[:avatar_upload_id]
            @user.profile_picture = id && consume_upload!(id, param: "avatar_upload_id", accept: %w[image/png image/jpeg], max_bytes: 10.megabytes).file.blob
          end
          @user.save!
          update_billing_address if v5_params.key?(:billing_address)
        end
        StripeCardholderService::Update.new(current_user: @user).run if @user.full_name_previously_changed? || @user.birthday_ciphertext_previously_changed?

        render "api/v5/users/show"
      rescue Errors::StripeInvalidNameError => e
        raise Api::V5::Error.validation_failed([{ param: "full_name", code: "invalid", message: e.message }])
      end

      def app_icons
        authorize_action!(current_user)
        @icons = AppIcons.new(current_user).to_h
      end

      def intercom_token
        @identity = IntercomIdentity.new(current_user)
        @token = @identity.token
      end

      private

      def prepare_intercom_token = authorize_action!(current_user)

      def prepare_update
        @user = current_user
        authorize_action!(@user)
      end

      def validate_update
        @user.assign_attributes(v5_params.slice(:full_name, :preferred_name, :birthday, :seasonal_themes_enabled))
        @user.notification_settings = v5_params[:notification_settings] if v5_params[:notification_settings]
        validate!(@user)
        validate_upload!(v5_params[:avatar_upload_id], param: "avatar_upload_id", accept: %w[image/png image/jpeg], max_bytes: 10.megabytes) if v5_params[:avatar_upload_id]
        return if v5_params[:billing_address].nil? || @user.stripe_cardholder

        raise Api::V5::Error.validation_failed([{ param: "billing_address", code: "invalid", message: "You need a card before you can set a billing address." }])
      end

      def update_billing_address
        cardholder = @user.stripe_cardholder
        return cardholder&.reset_billing_address_to_default! if v5_params[:billing_address].nil?

        cardholder.update!(v5_params[:billing_address].transform_keys { |key| :"stripe_billing_address_#{key}" })
      rescue ActiveRecord::RecordInvalid => e
        names = %i[line1 line2 city state postal_code country].to_h { |key| [:"stripe_billing_address_#{key}", "billing_address.#{key}"] }
        raise Api::V5::Error.validation_failed(e.record, names: names.merge(base: "billing_address"))
      end

    end
  end
end
