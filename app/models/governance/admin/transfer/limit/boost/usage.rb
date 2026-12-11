# frozen_string_literal: true

# == Schema Information
#
# Table name: governance_admin_transfer_limit_boost_usages
#
#  id                                            :bigint           not null, primary key
#  amount_cents                                  :integer          not null
#  created_at                                    :datetime         not null
#  updated_at                                    :datetime         not null
#  governance_admin_transfer_approval_attempt_id :bigint           not null
#  governance_admin_transfer_limit_boost_id      :bigint           not null
#
# Indexes
#
#  idx_on_governance_admin_transfer_approval_attempt_i_53b726ff07  (governance_admin_transfer_approval_attempt_id)
#  idx_on_governance_admin_transfer_limit_boost_id_9f39c995b3      (governance_admin_transfer_limit_boost_id)
#
# Foreign Keys
#
#  fk_rails_...  (governance_admin_transfer_approval_attempt_id => governance_admin_transfer_approval_attempts.id)
#  fk_rails_...  (governance_admin_transfer_limit_boost_id => governance_admin_transfer_limit_boosts.id)
#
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
