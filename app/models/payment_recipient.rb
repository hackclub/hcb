# frozen_string_literal: true

# == Schema Information
#
# Table name: payment_recipients
#
#  id                     :bigint           not null, primary key
#  email                  :text
#  information_ciphertext :text
#  name                   :string
#  payment_model          :string
#  created_at             :datetime         not null
#  updated_at             :datetime         not null
#  event_id               :bigint           not null
#
# Indexes
#
#  index_payment_recipients_on_event_id  (event_id)
#  index_payment_recipients_on_name      (name)
#
# Foreign Keys
#
#  fk_rails_...  (event_id => events.id)
#
class PaymentRecipient < ApplicationRecord
  has_paper_trail

  include Hashid::Rails

  default_scope { order_by_last_used }

  belongs_to :event
  has_many :ach_transfers
  has_many :increase_checks
  has_many :wires

  scope :order_by_last_used, -> { order(Arel.sql("(SELECT MAX(ach_transfers.created_at) FROM ach_transfers WHERE ach_transfers.payment_recipient_id = payment_recipients.id) DESC"), id: :desc) }

  validates_email_format_of :email
  normalizes :email, with: ->(email) { email.strip.downcase }

  has_encrypted :information, type: :json
  store :information, accessors: [:account_number, :routing_number, :bank_name, :address_line1, :address_line2, :address_city, :address_state, :address_zip, :address_postal_code, :recipient_country, :bic_code, :recipient_information, :recipient_company]

  def masked_account_number
    return account_number if account_number.length <= 4

    account_number.slice(-4, 4).rjust(account_number.length, "•")
  end

  def to_safe_hash
    base = {
      id: hashid,
      name:,
      email:,
    }

    case payment_model
    when AchTransfer.name
      base.merge({
                   masked_account_number:,
                   bank_name:,
                   routing_number:,
                 })
    when IncreaseCheck.name
      base.merge({
                   recipient_company:,
                   address_line1:,
                   address_line2:,
                   address_city:,
                   address_state:,
                   address_zip:,
                 })
    when Wire.name
      base.merge({
                   masked_account_number:,
                   bic_code:,
                   address_line1:,
                   address_line2:,
                   address_city:,
                   address_state:,
                   address_postal_code:,
                   recipient_country:
                 })
    else
      base
    end
  end

  def to_safe_json
    to_safe_hash.to_json
  end

end
