# frozen_string_literal: true

class CardGrantPolicy < ApplicationPolicy
  def new? = staff?(:write) || reader?
  def create? = admin_or_manager? && sender_admin_or_manager? && record.event.plan.card_grants_enabled?

  def show? = staff?(:read) || cardholder? || reader?
  alias_rule :transactions?, to: :show?

  def spending? = record.event.is_public? || staff?(:read) || reader?

  def edit_purpose? = (staff?(:read) || member?) && record.active?

  # Viewable regardless of status so canceled/converted grants can show the
  # "no further actions" blankslate; each action inside is gated separately.
  def edit_actions? = staff?(:read) || member?

  alias_rule :edit_usage_restrictions?, :edit_expiration?, :edit_balance?, :edit_topup?, :edit_withdraw?, to: :edit_purpose?

  def view_email? = staff?(:read) || member?

  def activate? = (staff?(:write) || (cardholder? && authorized_to_activate?)) && record.active?
  def cancel? = (admin_or_manager? || cardholder?) && record.active?

  def convert_to_reimbursement_report?
    (admin_or_manager? || (cardholder? && record.stripe_card_id.present?)) && record.active? && record.card_grant_setting.reimbursement_conversions_enabled?
  end

  def accept_as_reimbursement?
    (staff?(:write) || (cardholder? && authorized_to_activate?)) &&
      record.active? && record.stripe_card_id.nil? && record.allows_reimbursement_acceptance?
  end

  def disable_pre_authorization? = admin_or_manager? && record.pre_authorization_required?

  def update? = admin_or_manager? && record.active?
  alias_rule :toggle_one_time_use?, :topup?, :withdraw?, :permit_merchant?, to: :update?

  private

  # Admins outside the org check, as in Pundit: a grant on a deleted org has no org.
  def admin_or_manager? = staff?(:write) || manager?

  # Nil when authorizing a grant built for the #new page.
  def sender_admin_or_manager?
    return true if record.sent_by.nil?

    record.sent_by.admin? || Authz::Membership.role_at_least?(record.sent_by, record.event, :manager)
  end

  def authorized_to_activate?
    record.pre_authorization.nil? || record.pre_authorization.approved? || record.pre_authorization.fraudulent?
  end

  def cardholder? = record.user == user

end
