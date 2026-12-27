# frozen_string_literal: true

module Users
  class WrappedController < ApplicationController
    include UsersHelper
    skip_verify_authorized
    # Check access before set_data, which computes any metrics not yet cached.
    before_action :require_wrapped_access
    before_action :set_data

    def index
      ahoy.track "Wrapped #{Metric.year} viewed", user_id: current_user.id if current_user == @user

      render layout: "bare"
    end

    def data
      headers["Content-Disposition"] = "attachment; filename=wrapped.json"

      render json: @data
    end

    private

    # `bank_wrapped` decides access; `bank_wrapped_discoverability` only governs
    # nudges (see UsersHelper#show_wrapped_nudge?).
    def require_wrapped_access
      return if Flipper.enabled?(:bank_wrapped, current_user)

      render plain: "HCB Wrapped coming soon! I heard #{current_user&.first_name.presence&.concat("'s") || "you're"} on the naughty list 🎅"
    end

    def set_data
      if allowed_to?(:view_anyones_wrapped?, User) && params[:user_email].present?
        @user = User.find_by(email: params[:user_email])
      end
      @user ||= current_user
      spending_by_merchant = Metric::User::SpendingByMerchant.from(@user)

      @data = {
        individual: {
          name: @user.full_name,
          firstName: @user.first_name,
          id: @user.id,
          profilePicture: profile_picture_for(@user, 256),
          totalMoneySpent: Metric::User::TotalSpent.from(@user).metric,
          spendingByDate: Metric::User::SpendingByDate.from(@user).metric,
          ranking: spending_ranking,
          averageReceiptUploadTime: Metric::User::TimeToReceipt.from(@user).metric, # in seconds
          lostReceiptCount: Metric::User::LostReceiptCount.from(@user).metric,
          platinumCard: Metric::User::PlatinumCard.from(@user).metric,
          words: Metric::User::Words.from(@user).metric.first(20).to_h.keys, # needs a format change to an array (rn it's a has)
          spendingByLocation: Metric::User::SpendingByLocation.from(@user).metric, # needs a format change on the React-side, should match spendingByCat format
          spendingByCategory: Metric::User::SpendingByCategory.from(@user).metric,
          spendingByMerchant: spending_by_merchant.metric,
          topMerchant: spending_by_merchant.top_merchant, # { name:, icon: (an SVG, or nil) }
          cardGrantCount: Metric::User::CardGrantCount.from(@user).metric,
          cardGrantAmount: Metric::User::CardGrantAmount.from(@user).metric,
          reimbursementCount: Metric::User::ReimbursementCount.from(@user).metric,
          reimbursementAmount: Metric::User::ReimbursementAmount.from(@user).metric,
          wiseTransferCount: Metric::User::WiseTransferCount.from(@user).metric,
          wiseTransferAmount: Metric::User::WiseTransferAmount.from(@user).metric,
          bestFriend: Metric::User::MostInteractedWith.from(@user).metric,
          contractorEarnings: Metric::User::ContractorEarnings.from(@user).metric,
          contractorsPaid: Metric::User::ContractorsPaid.from(@user).metric
        },
        organizations: @user.events.with_attached_logo.to_h do |event|
          [
            event.name,
            {
              spendingByUser: Metric::Event::SpendingByUser.from(event).metric,
              category: nil,
              spent: Metric::Event::TotalSpent.from(event).metric,
              raised: Metric::Event::TotalRaised.from(event).metric,
              spendingByDate: Metric::Event::SpendingByDate.from(event).metric,
              spendingByLocation: Metric::Event::SpendingByLocation.from(event).metric,
              spendingByCategory: Metric::Event::SpendingByCategory.from(event).metric,
              spendingByMerchant: Metric::Event::SpendingByMerchant.from(event).metric,
              logo_url: event.logo.attached? ? Rails.application.routes.url_helpers.url_for(event.logo) : nil
            }
          ]
        end,
        hcb: {
          raised: Metric::Hcb::TotalRaised.metric,
          spent: Metric::Hcb::TotalSpent.metric,
          organizations: {
            total: Metric::Hcb::TotalEvents.metric,
            new: Metric::Hcb::NewEvents.metric,
          },
          users: {
            total: Metric::Hcb::TotalUsers.metric,
            new: Metric::Hcb::NewUsers.metric,
          },
          spendingByLocation: Metric::Hcb::SpendingByLocation.metric,
          spendingByCategory: Metric::Hcb::SpendingByCategory.metric,
          spendingByMerchant: Metric::Hcb::SpendingByMerchant.metric,
          merchantCount: Metric::Hcb::MerchantCount.metric,
          spendingByDate: Metric::Hcb::SpendingByDate.metric,
        },
      }
    end

    # The share of spenders who spent more than the user: 0 for the top
    # spender. Someone who didn't spend isn't ranked, so they come last rather
    # than (as `nil.to_f` would make them) first.
    def spending_ranking
      ranked = Metric::Hcb::SpendingByUser.metric.keys
      index = ranked.index(@user.id)
      return 1.0 if index.nil? || ranked.empty?

      index.to_f / ranked.size
    end

  end
end
