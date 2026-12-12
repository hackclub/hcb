# frozen_string_literal: true

# == Schema Information
#
# Table name: organizer_position_spending_controls
#
#  id                    :bigint           not null, primary key
#  active                :boolean          default(TRUE)
#  ended_at              :datetime
#  created_at            :datetime         not null
#  updated_at            :datetime         not null
#  organizer_position_id :bigint           not null
#
# Indexes
#
#  idx_org_pos_spend_ctrls_on_org_pos_id  (organizer_position_id)
#
# Foreign Keys
#
#  fk_rails_...  (organizer_position_id => organizer_positions.id)
#
class OrganizerPosition
  module Spending
    class Control < ApplicationRecord
      belongs_to :organizer_position
      has_many :allowances,
               class_name: "OrganizerPosition::Spending::Control::Allowance",
               foreign_key: "organizer_position_spending_control_id",
               dependent: :destroy,
               inverse_of: :control

      validate :one_active_control
      validate :inactive_control_has_end_date

      after_create :deactivate_other_controls

      def balance_cents
        total_allowances_amount_cents - total_spent_cents
      end

      def total_allowances_amount_cents
        allowances.sum(:amount_cents)
      end

      def total_spent_cents
        -transactions.sum(:amount_cents)
      end

      def transactions
        period = { "$gte": created_at.change(usec: 0), "$lte": ended_at || Time.current }

        # Grant cards spend from their card grant's ledger, so scoping to the
        # event's ledger leaves only the member's main-ledger cards.
        Ledger::Query.new({
                            "$and": [
                              { linked_object_type: "CardCharge" },
                              # Use the authorization date so settlement cannot move a charge between controls.
                              { "$or": [{ pending_at: period }, { pending_at: nil, datetime: period }] },
                            ]
                          }).execute(ledgers: [organizer_position.event.ledger])
                     # Ledger::Query cannot narrow to a card or count transactions, so these chain onto it.
                     .where(linked_object_id: CardCharge.where(stripe_card: organizer_position.stripe_cards).select(:id))
                     # NOT (declined or released AND no transaction): drops only holds that
                     # never settled. Pending holds stay in, and so does a declined or
                     # released item that a transaction did land on, since that money moved.
                     .where.not(status: [:declined, :released], ct_count: 0)
      end

      def deactivate
        if allowances.none?
          destroy
        else
          update active: false, ended_at: Time.current
        end
      end

      private

      def deactivate_other_controls
        organizer_position
          .spending_controls
          .where(active: true)
          .excluding(self)
          .update_all(active: false, ended_at: Time.current)
      end

      def one_active_control
        if organizer_position.spending_controls.where(active: true).size > 1
          errors.add(:organizer_position, "may only have one active spending control")
        end
      end

      def inactive_control_has_end_date
        if !active && ended_at.nil?
          errors.add(:ended_at, "must exist for inactive controls")
        end
      end

    end
  end

end
