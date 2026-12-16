# frozen_string_literal: true

class Authz::DonationPolicy < Authz::ApplicationPolicy
  def index? = staff?(:read)

  def show? = reader? || staff?(:read)
  alias_rule :export?, :export_donors?, to: :show?

  def create? = reader?
  alias_rule :payment_intent?, to: :create?

  def start_donation? = record.event.donation_page_available?
  def make_donation? = record.event.donation_page_available? && !record.event.demo_mode?

  def update? = manager?

  def update_email? = staff?(:write)
  alias_rule :resend_receipt?, :refund?, to: :update_email?

end
