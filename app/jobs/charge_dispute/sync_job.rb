# frozen_string_literal: true

class ChargeDispute
  class SyncJob < ApplicationJob
    queue_as :default

    def perform(stripe_dispute_id)
      ChargeDispute.sync!(stripe_dispute_id)
    end

  end

end
