# frozen_string_literal: true

module ReceiptReport
  class WeeklyJob < ApplicationJob
    queue_as :low
    def perform
      User.where(id: StripeCardholder.joins(:stripe_cards).select(:user_id))
          .or(User.where(id: EmburseCard.select(:user_id)))
          .find_each(batch_size: 100) do |user|
        SendJob.perform_later(user.id)
      end
    end

  end
end
