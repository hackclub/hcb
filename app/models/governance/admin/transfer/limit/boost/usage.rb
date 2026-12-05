# frozen_string_literal: true

module Governance
  module Admin
    module Transfer
      class Limit
        class Boost
          # The part of an approved transfer that a boost paid for. A boost can
          # only be used once, and the part it covers doesn't count against the
          # admin's usual limit.
          class Usage < ApplicationRecord
            has_paper_trail

            belongs_to :boost,
                       class_name: "Governance::Admin::Transfer::Limit::Boost",
                       foreign_key: "governance_admin_transfer_limit_boost_id",
                       inverse_of: :usages
            belongs_to :approval_attempt,
                       class_name: "Governance::Admin::Transfer::ApprovalAttempt",
                       foreign_key: "governance_admin_transfer_approval_attempt_id",
                       inverse_of: :boost_usages

            monetize :amount_cents
            validates :amount_cents, numericality: { greater_than: 0 }

          end

        end
      end
    end
  end
end
