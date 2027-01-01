# frozen_string_literal: true

class UserPolicy < ApplicationPolicy
  admin_resource :users

  public_field :api_name, :profile_picture, :hcb_staff
  api_field :email, :full_name, :preferred_name, :phone_number, :phone_number_verified, :birthday, :seasonal_themes_enabled, :staff_role,
            :discord_linked, :notification_settings, :card_locking_status, :task_summary, :created_at, with: :view_private?

  def show? = staff?(:read) || own_account?

  # Their name and picture in the API
  def api_show? = show? || Authz::UserVisibility.visible?(record, viewer: user, api:)
  # A person's own information, so its own rule.
  def view_private? = staff?(:read) || own_account?
  # What only HCB's own mobile app needs
  def use_first_party_helpers? = own_account?

  def edit? = staff?(:read) || own_account?
  alias_rule :edit_address?, :edit_payout?, :edit_tax?, :edit_featurepreviews?, :edit_security?,
             :edit_notifications?, :edit_integrations?, to: :edit?

  # In v4 the pretend override also needs the token's admin read scope.
  def edit_admin? = staff?(:read) || (own_account? && scoped_user.admin_override_pretend?)
  alias_rule :toggle_pretend_is_not_admin?, to: :edit_admin?

  def update? = staff?(:write) || own_account?
  alias_rule :generate_totp?, :enable_totp?, :disable_totp?, :disable_backup_codes?, :delete_profile_picture?,
             :reset_billing_address?, :start_sms_auth_verification?, :complete_sms_auth_verification?,
             :receipt_report?, :enable_feature?, :disable_feature?, :logout_session?, :logout_all?, to: :update?

  # A passkey signs its holder in on its own, and would keep working after an
  # impersonation ends.
  def register_webauthn? = own_account? && !user_session&.impersonated?

  def generate_backup_codes? = own_account?
  alias_rule :activate_backup_codes?, to: :generate_backup_codes?

  def admin_details? = staff?(:read)
  alias_rule :audit_log?, :admin_details_ach_transfers?, :admin_details_check_deposits?, :admin_details_disbursements?,
             :admin_details_emails?, :admin_details_emburse_cards?, :admin_details_increase_checks?,
             :admin_details_invoices?, :admin_details_lob_checks?, :admin_details_missing_receipts?,
             :admin_details_payments?, :admin_details_reimbursement_reports?, :admin_details_stripe_cards?,
             :admin_details_stripe_transactions?, to: :admin_details?

  # The admin page's Lock account, Running balance and Bypass phone
  # verification settings.
  alias_rule :change_admin_settings?, to: :admin?
  # The admin page's Access level, and locking or unlocking an admin's account
  # (the controller checks that the account is an admin's).
  alias_rule :change_access_level?, :lock_admin_accounts?, to: :superadmin?

  # A person's own information, so its own rule.
  # Their own "pretend not to be admin" setting. Staff who are pretending
  # still pass, to switch it back off.
  def change_pretend_is_not_admin? = own_account? && scoped_user.admin_override_pretend?

  # A person's own information, so its own rule.
  # Sessions started by impersonating them, in their security page's session
  # list: shown to auditors, and on an impersonated session.
  def view_impersonated_sessions? = staff?(:read) || user_session&.impersonated?

  # A person's own information, so its own rule.
  # Changing their phone number more often than the daily limit allows.
  def skip_phone_change_limit? = staff?(:write)

  def impersonate? = staff?(:write)
  alias_rule :suppress_card_locking?, :clear_card_locking_suppression?, to: :impersonate?

  # A person's own information, so its own rule.
  # The admin menu on a mention of this user: their email, and links to
  # their admin settings and to impersonate them (impersonate? decides that one).
  def view_admin_menu? = staff?(:read)

  # A person's own information, so its own rule.
  # Asked with User: opening someone else's Wrapped (their year's spending) by email.
  def view_anyones_wrapped? = staff?(:read)

  # People whose email address the user can see: themselves and the members of
  # their organizations. Smaller than who they can see at all.
  relation_scope do |relation|
    next relation.none if user.nil?

    event_ids = Authz::Membership.event_ids_with_role(user, :reader, within: api&.allowed_event_ids)
    relation.where(id: user.id).or(relation.where(id: OrganizerPosition.where(event_id: event_ids).select(:user_id)))
  end

  private

  def token_organizations = []
  def own_account? = user.present? && record == user

end
