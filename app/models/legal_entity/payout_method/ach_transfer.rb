# frozen_string_literal: true

# == Schema Information
#
# Table name: user_payout_method_ach_transfers
#
#  id                        :bigint           not null, primary key
#  account_number_ciphertext :text             not null
#  recipient_name            :string
#  routing_number_ciphertext :text             not null
#  created_at                :datetime         not null
#  updated_at                :datetime         not null
#
class LegalEntity
  class PayoutMethod < ApplicationRecord
    class AchTransfer < ApplicationRecord
      self.table_name = "user_payout_method_ach_transfers"
      has_encrypted :account_number, :routing_number
      validates :routing_number, format: { with: /\A\d{9}\z/, message: "must be 9 digits" }
      validates :account_number, format: { with: /\A\d+\z/, message: "must be only numbers" }

      # Fields whose stored value was carried over from the method being edited
      # (they were submitted still masked). Never shown unmasked in the form.
      attr_writer :restored_fields

      def restored_fields
        @restored_fields || []
      end

      # Overrides the legal entity's name on the transfer when present.
      normalizes :recipient_name, with: ->(name) { name.squish.presence }
      validates :recipient_name, length: { maximum: 250 }

      def self.permitted_attributes
        [:account_number, :routing_number, :recipient_name]
      end

      def kind
        "ach_transfer"
      end

      def icon
        "bank-account"
      end

      def name
        "an ACH transfer"
      end

      def human_kind
        "ACH transfer"
      end

      def title_kind
        "ACH Transfer"
      end

      def payout_summary
        "ACH transfer to account ending in ••••#{account_number.to_s.last(4)}"
      end

      def short_label
        last4 = account_number.to_s.last(4) if account_number.to_s.size >= 8
        last4.present? ? "#{title_kind} (••••#{last4})" : title_kind
      end

      def detail_summary
        last4 = account_number.to_s.last(4) if account_number.to_s.size >= 8
        last4.present? ? "Account ••••#{last4}" : "Bank account"
      end

      def currency
        "USD"
      end

      # See LegalEntity::PayoutMethod for the shared `create_transfer` contract.
      def create_transfer(event, amount:, payment_for:, recipient_name:, recipient_email:, user:, company_entry_description: nil, send_email_notification: false, **)
        bank_name = ColumnService.get("/institutions/#{routing_number}")["full_name"] rescue "Bank Account"

        event.ach_transfers.build(
          routing_number:,
          account_number:,
          creator: user,
          amount:,
          bank_name:,
          # `::AchTransfer` is the top-level model; an unqualified reference
          # would resolve to this class.
          payment_for: ::AchTransfer.truncate_payment_for(payment_for),
          recipient_name: self.recipient_name.presence || recipient_name, # the saved name wins over the caller's
          recipient_email:,
          company_entry_description:,
          send_email_notification:,
        )
      end

    end

  end

end
