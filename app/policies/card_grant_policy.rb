# frozen_string_literal: true

class CardGrantPolicy < ApplicationPolicy
  sensitive :email, with: :view_email?

  def new? = staff?(:write) || reader?
  def create? = admin_or_manager? && sender_admin_or_manager? && record.event.plan.card_grants_enabled?

  def show? = staff?(:read) || cardholder? || reader?
  alias_rule :transactions?, to: :show?

  def spending? = record.event.publicly_visible? || staff?(:read) || reader?

  def edit_purpose? = (staff?(:read) || member?) && record.active?
  alias_rule :edit_actions?, :edit_usage_restrictions?, :edit_expiration?, :edit_balance?, :edit_topup?, :edit_withdraw?, to: :edit_purpose?
  # The settings and pre-authorization buttons in the grant's header.
  alias_rule :view_settings_button?, to: :admin_or_member?

  # The address the grant was sent to. Readers see the grantee's name only.
  def view_email? = staff?(:read) || member?
  # Matching grants by that address (and the grantee's full name) in the org's
  # grant search. Asked about a grant on the org.
  alias_rule :search_by_email?, to: :view_email?

  # The org's view of the grant: the org nav, the grant page itself while
  # pre-authorization is pending, and the grant page instead of the public
  # spending page. Everyone else gets the grantee's or the public view.
  alias_rule :view_as_team?, :view_pre_authorization_details?, :view_grant_details?, to: :auditor_or_reader?

  # The grant's controls (pause spending, convert to a reimbursement report).
  # The grantee gets them too, which the view checks.
  alias_rule :use_grant_controls?, to: :admin_or_member?

  # Whether the grant page offers the support form.
  def contact_support? = cardholder? || staff?(:write) || member?

  def activate? = (staff?(:write) || (cardholder? && authorized_to_activate?)) && record.active?
  # Still allowed once the grant is canceled, so that repeating the request
  # succeeds. Check `record.active?` too before offering a cancel button.
  def cancel? = (admin_or_manager? || cardholder?) && (record.active? || record.canceled?)

  def convert_to_reimbursement_report?
    (admin_or_manager? || cardholder?) && record.active? && record.card_grant_setting.reimbursement_conversions_enabled?
  end

  def disable_pre_authorization? = admin_or_manager? && record.pre_authorization_required?

  def update? = admin_or_manager? && record.active?
  alias_rule :toggle_one_time_use?, :topup?, :withdraw?, :permit_merchant?, to: :update?

  private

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
