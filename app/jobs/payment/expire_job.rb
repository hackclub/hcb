# frozen_string_literal: true

class Payment
  class ExpireJob < ApplicationJob
    queue_as :low
    discard_on ActiveJob::DeserializationError

    def perform(payment)
      payment.expire!
    end

  end

end
