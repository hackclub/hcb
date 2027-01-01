# frozen_string_literal: true

class StripeCardholderPolicy < ApplicationPolicy
  admin_resource :cards

  api_field :stripe_billing_address_line1, :stripe_billing_address_line2, :stripe_billing_address_city, :stripe_billing_address_state,
            :stripe_billing_address_postal_code, :stripe_billing_address_country, :stripe_email, :stripe_phone_number, with: :view_address?

  # A person's own information, so its own rule.
  def view_address? = staff?(:read) || (user.present? && record.user == user)

  private

  def token_organizations = []

end
