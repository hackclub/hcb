# frozen_string_literal: true

class EventPolicy < ApplicationPolicy
  admin_resource :organizations

  public_field :name, :slug, :website, :category, :is_public, :public_message, :demo_mode, :financially_frozen,
               :logo, :background_image, :donation_header_image, :created_at
  api_field :donation_page_url, :web_url
  api_field :parent_id, :scoped_tag_ids, with: :view_parent?
  api_field :balance_cents, with: :show?
  api_field :role, :role_inherited, :position, with: :view_own_role?
  api_field :short_name, :description, :country, :is_indexable, :hidden_at, :stripe_card_logo, :features, :plan_name,
            :fee_rate, :address, :contact_email, :generate_monthly_announcement, with: :view_team_fields?
  api_field :donation_reply_to_email, with: :view_team_fields?
  secret :increase_account_id

  def index? = user.present?
  def index_in_v4? = auditor_or_reader?
  # Asked with Event: every org, not only the viewer's, in the org switcher;
  # and the orgs' names on the money printer leaderboard.
  alias_rule :list_every_organization?, :view_money_printer_names?, to: :auditor?

  # Event homepage
  def show? = publicly_visible? || auditor_or_reader?
  def show_in_v4? = auditor_or_reader?

  # Pages about one of the org's records (a card grant's pre-authorization)
  # show the org's nav to its team and the viewer's own nav to anyone else.
  alias_rule :view_org_nav?, to: :auditor_or_reader?

  # In the API: the settings a team keeps to itself, where the organization
  # sits under another, and the caller's own place in it. Staff have no role.
  alias_rule :view_team_fields?, to: :auditor_or_reader?
  def view_parent? = record.parent.nil? || allowed_to?(:show?, record.parent)
  def view_own_role? = (api.nil? || api.organization_allowed?(record)) && Authz::Membership.role_at_least?(user, record, :reader)
  alias_rule :change_transparency?, to: :update?

  # Turbo frames for the event homepage (show)
  alias_rule :team_stats?, :recent_activity?, :balance_transactions?, :balance_chart?,
             :merchants_chart?, :categories_chart?, :tags_chart?, :users_chart?,
             :money_flow_chart?, :transaction_heatmap?, :transactions?, :transactions_list?,
             :merchants_filter?, :stats?, to: :show?

  # Homepage chrome for the team: "you" instead of "they" in empty states (and no
  # outsider banners), links from the homepage into the team's own pages, live
  # updates, and quick actions.
  alias_rule :view_as_team?, :link_to_team_pages?, :subscribe_to_updates?, to: :auditor_or_reader?
  alias_rule :view_quick_actions?, to: :admin_or_member?
  # Rejected transfers and card grants in the homepage's recent activity.
  alias_rule :view_rejected_transfers?, to: :auditor_or_reader?

  def toggle_hidden? = staff?(:write)
  def new? = staff?(:write)
  def create? = staff?(:write)

  def balance_by_date? = publicly_visible? || auditor_or_reader?

  # Staff tools on the org's transactions: running balances, ordering by when
  # transactions were mapped, and the transactions list as a page of its own
  # outside its frame.
  alias_rule :view_running_balances?, :order_transactions?, :view_transactions_list_as_page?, to: :auditor?

  # Readers may view settings; every settings form is disabled unless
  # `update?` passes, and mutations are gated on `update?` server-side.
  def edit? = auditor_or_reader?

  # pinning a transaction to an event
  def pin? = admin_or_member?
  alias_rule :unpin?, to: :pin?

  # Rows on the org's lists (transfers, payments, invoices, a contractor's
  # payments, pinned transactions) open the transaction for its team. The
  # unpin button shows to the same viewers; unpin? decides whether it works.
  alias_rule :link_transactions?, :view_unpin_button?, to: :auditor_or_reader?

  # Memos from the org's other transactions, suggested when renaming one.
  alias_rule :view_memo_suggestions?, to: :admin_or_member?

  def permit_merchant? = admin_or_manager?

  def update? = admin_or_manager?
  alias_rule :remove_header_image?, :remove_background_image?, :remove_logo?, :enable_feature?,
             :disable_feature?, to: :update?
  # The link that resets when the donation goal starts counting: managers of
  # the org or a parent org, not admins.
  def reset_donation_goal? = Authz::Membership.role_at_least?(user, record, :manager)

  def validate_slug? = admin_or_member?

  # The admin tab in the org's settings.
  alias_rule :view_admin_settings?, to: :auditor?

  def destroy? = staff?(:write) && record.demo_mode?
  def team? = publicly_visible? || auditor_or_reader?
  # The team page: the mailto link to every member, and searching members by email.
  alias_rule :view_member_emails?, :search_by_email?, to: :auditor_or_reader?
  # The org's contact email, often a person's address. A person's own
  # information, so its own rule.
  def view_contact_email? = staff?(:read)
  # A person's own information, so its own rule.
  # Filtering the team by members' ages.
  def filter_active_teenagers? = staff?(:read)
  def announcement_overview? = publicly_visible? || published_announcements? || auditor_or_reader?
  # Drafts (and the upcoming monthly announcement) and who follows the org.
  alias_rule :view_announcement_drafts?, :view_followers?, to: :auditor_or_reader?
  def feed? = announcement_overview?
  # The "Create" button on the announcements tab. Whether it's enabled asks
  # AnnouncementPolicy#new?.
  alias_rule :view_create_announcement_button?, to: :admin_or_member?
  def emburse_card_overview? = publicly_visible? || auditor_or_reader?
  def card_overview? = show? && record.approved? && record.plan.cards_enabled?
  def card_overview_in_v4? = show_in_v4? && card_overview?

  # On the cards tab: last four digits (and searching on them), card rows
  # that open the card's page, the card ordering pitch and form, and the
  # link to the viewer's own cards.
  alias_rule :view_card_number?, :open_card_page?, :view_card_ordering?, :view_your_cards_link?, to: :auditor_or_reader?

  def new_stripe_card? = create_stripe_card?
  def create_stripe_card? = admin_or_member? && is_not_demo_mode?
  # The "Order a card" buttons on the cards tab.
  alias_rule :view_order_card_button?, to: :admin_or_member?
  def documentation? = auditor_or_reader? && record.plan.documentation_enabled?
  def statements? = show?
  # Account verification deposits in the org's transaction lists and statements,
  # and the comments and merchant details in its transaction exports.
  alias_rule :view_verification_deposits?, :export_transaction_details?, to: :auditor_or_reader?
  def statement_of_activity? = show? && staff?(:read)
  def async_balance? = show?
  def async_sub_organization_balance? = sub_organizations?
  def async_sub_organization_balances? = sub_organizations?
  # Hack Club HQ shows yearly insights only to these viewers.
  alias_rule :view_full_history?, to: :auditor_or_reader?

  # Organizations on plans that hide income and expenses (Hack Club HQ and
  # Hack Club Affiliates) omit Total revenue, Total expenses, and Money Flow
  # for everyone except users with the Flipper flag enabled.
  def view_income_and_expenses?
    return false unless show?
    return true unless record.plan&.hides_income_and_expenses?

    user.present? && Flipper.enabled?(:view_hq_income_and_expenses, user)
  end

  def create_transfer? = admin_or_manager? && !record.demo_mode?
  def new_transfer? = auditor_or_reader? && !record.demo_mode?
  # Sending an ACH transfer, check, wire or Wise transfer directly. Orgs with
  # Payments send a payment instead, so there only admins can (auditors can
  # open the forms). HCB transfers don't ask these.
  def new_manual_transfer? = staff?(:read) || (reader? && !record.payments_enabled?)
  def create_manual_transfer? = create_transfer? && (staff?(:write) || !record.payments_enabled?)
  def g_suite_overview? = auditor_or_reader? && is_not_demo_mode? && record.plan.google_workspace_enabled?
  def g_suite_create? = admin_or_manager? && is_not_demo_mode? && record.plan.google_workspace_enabled?
  def g_suite_verify? = auditor_or_reader? && is_not_demo_mode? && record.plan.google_workspace_enabled?
  def transfers? = show? && record.plan.transfers_enabled?

  # The "get started" guide an empty tab shows its team instead of an empty list.
  alias_rule :view_get_started_guides?, to: :auditor_or_reader?

  def payments?
    show? && record.plan.transfers_enabled? && record.payments_enabled?
  end

  # The contractors list is visible in transparency mode (public events),
  # but only shows status/name/period/purpose to the public. Sensitive
  # details (email, rate, totals, invoices) are gated by contractor_details?.
  def contractors?
    show? && record.plan.transfers_enabled? && record.plan.contractors_enabled? &&
      record.contractors_enabled?
  end

  # Contractor PII, pay rates, payment totals, and invoices — org members only.
  def contractor_details? = contractors? && auditor_or_reader?

  # A frozen org can't start payments, but can still cancel the ones it has.
  def new_payment? = payments? && new_transfer? && !record.financially_frozen?
  def create_payment? = manage_payments? && !record.financially_frozen?
  def manage_payments? = payments? && create_transfer?
  def transfers_in_v4? = show_in_v4? && transfers?
  def payments_in_v4? = show_in_v4? && payments?
  # Payout details that recipients entered themselves (an account's last
  # digits, a mailing address) are theirs, not org data: only who the web
  # payment page shows them to sees them, which leaves out the teams of parent
  # orgs. Asked with `with:`, since the org of a payment can be deleted (nil).
  def recipient_payout_details? = staff?(:read) || staff?(:write) || (user.present? && record.present? && record.users.exists?(id: user.id))
  # The org's saved recipients to pick from on the transfer forms, and
  # matching recipients' emails when searching the transfers and payments pages.
  alias_rule :choose_saved_recipients?, :search_recipient_emails?, to: :auditor_or_reader?

  def card_grant_overview?
    (publicly_visible? || auditor_or_reader?) && (record.plan.card_grants_enabled? || record.card_grants.any?)
  end

  def bulk_upload_card_grants? = admin_or_manager? && record.plan.card_grants_enabled?
  # The "Send a grant" and "Upload a CSV" buttons on the card grants page.
  alias_rule :view_send_grant_button?, to: :admin_or_member?
  def promotions? = auditor_or_reader?
  # Which perks this viewer can claim on the promotions page.
  def claim_manager_perks? = admin_or_manager? && is_not_demo_mode? && record.plan.promotions_enabled?
  def claim_member_perks? = admin_or_member? && is_not_demo_mode? && record.plan.promotions_enabled?
  def reimbursements_pending_review_icon? = show?
  def contractors_pending_review_icon? = show?
  # The team filing a report for someone: the public form leaves the email
  # blank, the report names them as its inviter, and they go back to the
  # org's reimbursements after creating or deleting one.
  alias_rule :skip_reimbursee_prefill?, :record_as_inviter?, :return_to_org_reimbursements?, to: :auditor_or_reader?
  # Someone whose own report is on an org they aren't on sees their own nav
  # on it; staff see the org's.
  alias_rule :view_org_nav_on_own_reports?, to: :auditor?
  def reimbursements? = auditor_or_reader? && record.plan.reimbursements_enabled?
  # The reimbursements settings icon and "New" button.
  alias_rule :manage_reimbursements?, to: :admin_or_member?
  def employees? = auditor_or_reader? && Flipper.enabled?(:payroll_2025_02_13, record)

  # Gating on the sub-organizations this viewer may see, rather than on all of
  # them: a page that exists only for organizations with a private roster
  # gives away that the roster is there.
  def sub_organizations?
    (publicly_visible? || auditor_or_reader?) && (record.subevents_enabled? || record.visible_subevents(scoped_user).exists?)
  end
  alias_rule :async_sub_organization_rows?, to: :sub_organizations?
  # Live scoped tag updates, and whether the list includes sub-organizations
  # that aren't transparent.
  alias_rule :view_scoped_tags?, :view_private_sub_organizations?, to: :auditor_or_reader?

  def sub_organizations_in_v4? = auditor_or_reader? && sub_organizations?

  def create_sub_organization?
    return false unless record.subevents_enabled?

    admin_or_manager? || (Flipper.enabled?(:member_subevent_creation, record) && member?)
  end

  # The parent's managers are emailed about sub-organizations created by
  # anyone who isn't one. Asked as the creator, about the parent.
  alias_rule :create_sub_organization_without_notifying_managers?, to: :admin_or_manager?

  # Marking an expense as repaid by money in on the org's own ledger that
  # isn't a transfer (Repayment.repaying_ledger_items).
  alias_rule :link_money_in_as_repayment?, to: :admin_or_member?

  def donation_overview? = show? && donation_page?
  def donation_page? = record.approved? && record.plan.donations_enabled? && record.donation_page_enabled?
  # Donor names (anonymous ones too) and emails on the donations page and in
  # its search.
  alias_rule :view_donor_details?, to: :auditor_or_reader?
  # The org's own team gets a blank donation form rather than one filled in
  # with their name and email.
  alias_rule :skip_donor_prefill?, to: :auditor_or_reader?
  # Public on transparent orgs: the tab lists each invoice's status, date,
  # contact name and amount. Contact emails and addresses are in the invoice
  # form, which InvoicePolicy#new? keeps to the team.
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
  # The admin settings tab's fields (plan, risk level, point of contact and
  # the rest), and update taking the full list of params.
  alias_rule :change_admin_settings?, to: :admin?
  # The Approve, Mark as pending and Reject buttons on the admin review page.
  alias_rule :approve_or_reject?, to: :admin?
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
  def ledger? = publicly_visible? || auditor_or_reader?
  # Sorting tables and filtering by tag on the ledger and other org-level lists.
  alias_rule :sort_tables?, :filter_by_tag?, to: :auditor_or_reader?
  # Linking this organization's name in a sub-organization's breadcrumb.
  alias_rule :link_from_breadcrumb?, to: :auditor_or_reader?

  # Lists in the API. Everything in one passes show?
  relation_scope { |relation| relation.where(id: own_event_ids(:reader)) }
  # The directory of public organizations
  relation_scope(:public) { |relation, **| relation.where(id: Event.indexable.not_hidden.approved.reorder(nil).select(:id)) }
  relation_scope(:own) { |relation| relation.where(id: OrganizerPosition.where(user:).select(:event_id)).merge(within_token(relation)) }
  relation_scope(:children) do |relation|
    relation.where(id: Event.publicly_visible.not_hidden.reorder(nil).select(:id)).or(relation.where(id: own_event_ids(:reader)))
  end
  relation_scope(:transfer_destinations) do |relation|
    relation.where(id: Event.accepting_public_transfers.approved.reorder(nil).select(:id)).or(relation.where(id: own_event_ids(:reader)))
  end
  relation_scope(:visible) do |relation|
    relation.where(id: Event.publicly_visible.reorder(nil).select(:id)).or(relation.where(id: own_event_ids(:reader)))
  end

  private

  def own_event_ids(role) = Authz::Membership.event_ids_with_role(user, role, within: api&.allowed_event_ids)
  def within_token(relation) = api&.organization_limited? ? relation.klass.where(id: api.allowed_event_ids) : relation.klass.all

  def membership_event = record

  def signee? = OrganizerPosition.find_by(event: record, user:)&.is_signee? || false
  def is_not_demo_mode? = !record.demo_mode?
  def publicly_visible? = record.publicly_visible?
  # A private org's published announcements are public; a demo org's never are.
  def published_announcements? = is_not_demo_mode? && record.announcements.published.any?

end
