# frozen_string_literal: true

class CardGrant
  class ZeroJob < ApplicationJob
    queue_as :low

    def perform

      CardGrant.where.not(status: :active).includes(:ledger).find_each do |card_grant|
        next if card_grant.balance.zero?

        changed_at = card_grant.last_time_change_to(status: :canceled) ||
                     card_grant.last_time_change_to(status: :expired) ||
                     card_grant.last_time_change_to(status: :converted_to_reimbursement) ||
                     card_grant.updated_at
        next if changed_at > 1.week.ago

        card_grant.zero!(allow_topups: true)
      end

    end

  end

end
