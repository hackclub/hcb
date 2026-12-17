# frozen_string_literal: true

module Governance
  module Admin
    module Transfer
      class Limit
        class BoostsController < ApplicationController
          before_action :set_user
          before_action :set_limit

          def create
            authorize! @limit, to: :grant_boost?

            if @limit.new_record?
              return redirect_back_or_to admin_user_path(@user), flash: { error: "#{@user.name} needs an admin transfer limit before it can be boosted." }
            end

            boost = @limit.grant_boost(
              amount_cents: Monetize.parse(params[:amount]).cents,
              duration_in_hours: params[:duration_in_hours],
              reason: params[:reason]
            )

            if boost
              redirect_back_or_to admin_user_path(@user), flash: { success: "Boosted admin transfer limit by #{boost.amount.format} until #{boost.expires_at.strftime("%b %-d, %Y %-l:%M %p %Z")}." }
            else
              redirect_back_or_to admin_user_path(@user), flash: { error: @limit.errors.full_messages.to_sentence }
            end
          end

          def revoke
            authorize! @limit, to: :revoke_boost?
            raise ActiveRecord::RecordNotFound if @limit.new_record?

            boost = @limit.boosts.find { |b| b.to_s == params[:boost] } || raise(ActiveRecord::RecordNotFound)
            @limit.revoke_boost!(boost)

            redirect_back_or_to admin_user_path(@user), flash: { success: "Revoked #{boost.amount.format} admin transfer limit boost." }
          end

          private

          def set_user
            @user = User.friendly.find(params[:id])
          end

          def set_limit
            @limit = Governance::Admin::Transfer::Limit.find_by(user: @user) || Governance::Admin::Transfer::Limit.new(user: @user)
          end

        end

      end
    end
  end
end
