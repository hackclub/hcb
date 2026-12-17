# frozen_string_literal: true

class EventPolicy < ApplicationPolicy
  def index? = user.present?
  def index_in_v4? = auditor_or_reader?

  # Event homepage
  def show? = is_public || auditor_or_reader?
  def show_in_v4? = auditor_or_reader?

  # Turbo frames for the event homepage (show)
  alias_rule :team_stats?, :recent_activity?, :balance_transactions?, :balance_chart?,
             :merchants_chart?, :categories_chart?, :tags_chart?, :users_chart?,
             :money_flow_chart?, :transaction_heatmap?, :transactions?, :transactions_list?,
             :merchants_filter?, :stats?, to: :show?

  def toggle_hidden? = staff?(:write)
  def new? = staff?(:write)
  def create? = staff?(:write)

  def balance_by_date? = is_public || auditor_or_reader?

  # Readers may view settings; every settings form is disabled unless
  # `update?` passes, and mutations are gated on `update?` server-side.
  def edit? = auditor_or_reader?

  # pinning a transaction to an event
  def pin? = admin_or_member?
  alias_rule :unpin?, to: :pin?

  def permit_merchant? = admin_or_member?

  def update? = admin_or_manager?
  alias_rule :remove_header_image?, :remove_background_image?, :remove_logo?, :enable_feature?,
             :disable_feature?, :toggle_fee_waiver_eligible?, to: :update?
  # The link that resets when the donation goal starts counting: managers of
  # the org or a parent org, not admins.
  def reset_donation_goal? = Authz::Membership.role_at_least?(user, record, :manager)

  def validate_slug? = admin_or_member?

  def destroy? = staff?(:write) && record.demo_mode?
  def team? = is_public || auditor_or_reader?
  def announcement_overview? = is_public || record.announcements.published.any? || auditor_or_reader?
  def feed? = announcement_overview?
  # The "Create" button on the announcements tab. Whether it's enabled asks
  # AnnouncementPolicy#new?.
  alias_rule :view_create_announcement_button?, to: :admin_or_member?
  def emburse_card_overview? = is_public || auditor_or_reader?
  def card_overview? = show? && record.approved? && record.plan.cards_enabled?
  def card_overview_in_v4? = show_in_v4? && card_overview?
  def new_stripe_card? = create_stripe_card?
  def create_stripe_card? = admin_or_member? && is_not_demo_mode?
  # The "Order a card" buttons on the cards tab.
  alias_rule :view_order_card_button?, to: :admin_or_member?
  def documentation? = auditor_or_reader? && record.plan.documentation_enabled?
  def statements? = show?
  def statement_of_activity? = show? && staff?(:read)
  def async_balance? = show?
  def async_sub_organization_balance? = sub_organizations?
  def async_sub_organization_balances? = sub_organizations?
  # Hack Club HQ shows its total revenue and expenses, money flow chart and
  # yearly insights only to these viewers.
  alias_rule :view_full_history?, to: :auditor_or_reader?
  def create_transfer? = admin_or_manager? && !record.demo_mode?
  def new_transfer? = auditor_or_reader? && !record.demo_mode?
  def g_suite_overview? = auditor_or_reader? && is_not_demo_mode? && record.plan.google_workspace_enabled?
  def g_suite_create? = admin_or_manager? && is_not_demo_mode? && record.plan.google_workspace_enabled?
  def g_suite_verify? = auditor_or_reader? && is_not_demo_mode? && record.plan.google_workspace_enabled?
  def transfers? = show? && record.plan.transfers_enabled?

  def payments?
    Flipper.enabled?(:payments_contractors_refresh_2026_06_26, record) && show? && record.plan.transfers_enabled?
  end

  # The contractors list is visible in transparency mode (public events),
  # but only shows status/name/period/purpose to the public. Sensitive
  # details (email, rate, totals, invoices) are gated by contractor_details?.
  def contractors?
    Flipper.enabled?(:payments_contractors_refresh_2026_06_26, record) && show? &&
      record.plan.transfers_enabled? && record.plan.contractors_enabled?
  end

  # Contractor PII, pay rates, payment totals, and invoices — org members only.
  def contractor_details? = contractors? && auditor_or_reader?

  def new_payment? = payments? && new_transfer?
  def create_payment? = payments? && create_transfer?
  def transfers_in_v4? = show_in_v4? && transfers?

  def card_grant_overview?
    (is_public || auditor_or_reader?) && (record.plan.card_grants_enabled? || record.card_grants.any?)
  end

  def bulk_upload_card_grants? = admin_or_manager? && record.plan.card_grants_enabled?
  def promotions? = auditor_or_reader?
  def reimbursements_pending_review_icon? = show?
  def contractors_pending_review_icon? = show?
  def reimbursements? = auditor_or_reader? && record.plan.reimbursements_enabled?
  def employees? = auditor_or_reader? && Flipper.enabled?(:payroll_2025_02_13, record)

  # Gating on the sub-organizations this viewer may see, rather than on all of
  # them: a page that exists only for organizations with a private roster
  # gives away that the roster is there.
  def sub_organizations?
    (is_public || auditor_or_reader?) && (record.subevents_enabled? || record.visible_subevents(scoped_user).exists?)
  end
  alias_rule :async_sub_organization_rows?, to: :sub_organizations?

  def sub_organizations_in_v4? = auditor_or_reader? && sub_organizations?

  def create_sub_organization?
    return false unless record.subevents_enabled?

    admin_or_manager? || (Flipper.enabled?(:member_subevent_creation, record) && member?)
  end

  def donation_overview? = show? && donation_page?
  def donation_page? = record.approved? && record.plan.donations_enabled? && record.donation_page_enabled?
  def invoices? = show? && record.approved? && (record.plan.invoices_enabled? || record.invoices.any?)
  def export_invoices? = invoices? && auditor_or_reader?
  def sponsors? = invoices? && auditor_or_reader?
  # The "Send an invoice" button on the invoices tab, and whether the invoice
  # form's submit button is enabled. Creating the invoice asks
  # InvoicePolicy#create?.
  alias_rule :view_send_invoice_button?, to: :admin_or_member?
  alias_rule :submit_invoice_form?, to: :auditor_or_reader?
  def account_number? = (staff?(:read) || manager?) && record.plan.account_number_enabled?
  def toggle_event_tag? = staff?(:write)
  def audit_log? = staff?(:read)
  def termination? = staff?(:read)
  def can_invite_user? = admin_or_manager?
  def claim_point_of_contact? = staff?(:write)
  def activation_flow? = staff?(:write) && record.demo_mode?
  def activate? = staff?(:write) && record.demo_mode?
  def toggle_scoped_tag? = admin_or_manager?
  # The viewer's own name above the comment box. Asked about the page's org
  # with `with: EventPolicy`, so a page without one asks about nil and only
  # auditors and admins see it there.
  alias_rule :view_own_name_on_comments?, to: :auditor_or_reader?
  def request_call? = signee?
  alias_rule :hide_onboarding_message?, to: :request_call?
  def ledger? = is_public || auditor_or_reader?

  private

  def membership_event = record

  def signee? = OrganizerPosition.find_by(event: record, user:)&.is_signee? || false
  def is_not_demo_mode? = !record.demo_mode?
  def is_public = record.is_public?

end
