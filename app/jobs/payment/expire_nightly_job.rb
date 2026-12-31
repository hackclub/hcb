# frozen_string_literal: true

class Payment
  class ExpireNightlyJob < ApplicationJob
    queue_as :low

    def perform
      Payment.possibly_expired.find_each do |payment|
        Payment::ExpireJob.perform_later(payment) if payment.past_expiration?
      end
    end

  end

end
