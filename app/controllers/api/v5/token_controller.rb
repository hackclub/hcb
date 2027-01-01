# frozen_string_literal: true

module Api
  module V5
    # The token making the request.
    class TokenController < ApplicationController
      operation :show, "token.retrieve", scope: :none, organization: :none
      operation :revoke, "token.revoke", scope: :none, confirmation: :none, rule: :revoke?, organization: :none,
                                         mcp: false, mcp_reason: "This would end the connection. The user can disconnect the app in their HCB settings."

      def show
        @token = find_token
        render :show
      end

      def revoke
        @token.revoke!
        render :show
      end

      private

      def prepare_revoke = @token = find_token

      def find_token
        authorize_action!(current_authorization)
        current_authorization
      end

    end
  end
end
