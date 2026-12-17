# frozen_string_literal: true

require "cgi"

module EventsHelper
  EventReviewStatus = Data.define(:label, :badge_class, :explanation)

  # Copy for the admin review modal: the state's badge label, badge colour, and
  # a line explaining which transitions are still available.
  def event_review_status(event)
    if event.approved?
      EventReviewStatus.new(label: "Approved", badge_class: "bg-success", explanation: "You can still bring it back to pending or reject it.")
    elsif event.rejected?
      EventReviewStatus.new(label: "Rejected", badge_class: "bg-error", explanation: "This organization was rejected, which can't be undone.")
    else
      EventReviewStatus.new(label: "Pending", badge_class: "bg-pending", explanation: "This organization is waiting on your review.")
    end
  end

  # Items in the NAV_ITEMS array can be either nav links or sections, and are rendered in order:

  # Nav link schema
  # name (string): nav item name, displayed in sidebar and placeholder page
  # path_proc (event_id -> string): path used as link href
  # tooltip (string): description shown on hover and on placeholder page
  # dynamic_tooltip (event -> string): different tooltip to show based on event data
  # icon (string): name of icon to display beside name
  # symbol (symbol): shows nav item as selected when matches with argument passed to event_nav
  # available_proc (event -> boolean): whether or not the nav item is available for the given event
  # adminTool (boolean, optional): whether or not the nav item is shown as an admin tool
  # async_badge_proc (event -> string, optional): path to a turbo frame that will be displayed as a badge in the top-right corner of the icon
  # data (hash, optional): HTML data attributes on the link

  # Section schema
  # section (string): name of the section
  # available_proc (event -> boolean): whether or not the section header should be shown for the given event

  # Dropdown menu schema
  # dropdown (string): name of the dropdown menu
  # available_proc (event -> boolean): whether or not the dropdown and any of its items are available for the given event
  # tooltip (string): description shown on hover and on placeholder page
  # icon (string): name of icon to display beside name
  # dropdown_items (array of nav links): nav links for this dropdown menu. icon, async_badge_proc, and dynamic_tooltip are not supported.

  NAV_ITEMS = [
    {
      name: "Activate",
      path_proc: ->(event_id) { event_activation_flow_path(event_id:) },
      tooltip: "Activate this organization",
      icon: "checkmark",
      symbol: :activation_flow,
      adminTool: true,
      available_proc: ->(event) { allowed_to?(:activation_flow?, event) }
    },
    {
      name: "Sign",
      path_proc: lambda do |event_id|
        event = Event.friendly.find_by_friendly_id(event_id)
        if event.present?
          contract_party_path(event.contracts_pending_on_hcb.first.party(:hcb))
        else
          nil
        end
      end,
      tooltip: "Sign the fiscal sponsorship contract as HCB",
      icon: "checkmark",
      adminTool: true,
      available_proc: ->(event) { event.financially_frozen? && event.contracts_pending_on_hcb.one? && event.contracts.signed.none? }
    },
    {
      name: "Home",
      path_proc: ->(event_id) { event_path(id: event_id) },
      tooltip: "See everything at-a-glance",
      icon: "home",
      symbol: :home,
      available_proc: ->(event) { allowed_to?(:show?, event) }
    },
    {
      name: "Announcements",
      path_proc: ->(event_id) { event_announcement_overview_path(event_id:) },
      tooltip: "View your announcements",
      icon: "announcement",
      symbol: :announcements,
      available_proc: ->(event) { allowed_to?(:announcement_overview?, event) }
    },
    {
      name: "Transactions",
      path_proc: ->(event_id) { event_ledger_path(event_id:) },
      tooltip: "View detailed ledger",
      icon: "bank-account",
      symbol: :transactions,
      available_proc: ->(event) { allowed_to?(:transactions?, event) }
    },
    {
      name: "Account numbers",
      path_proc: ->(event_id) { account_number_event_path(id: event_id) },
      tooltip: "View account numbers",
      icon: "hashtag",
      symbol: :account_number,
      available_proc: ->(event) { allowed_to?(:account_number?, event) }
    },
    {
      section: "Receive",
      available_proc: ->(event) { allowed_to?(:donation_overview?, event) || allowed_to?(:invoices?, event) || allowed_to?(:index?, event.check_deposits.build) }
    },
    {
      name: "Donations",
      path_proc: ->(event_id) { event_donation_overview_path(event_id:) },
      tooltip: "Support this organization",
      icon: "support",
      data: { tour_step: "donations" },
      symbol: :donations,
      available_proc: ->(event) { allowed_to?(:donation_overview?, event) }
    },
    {
      name: "Invoices",
      path_proc: ->(event_id) { event_invoices_path(event_id:) },
      tooltip: "Collect sponsor payments",
      icon: "payment-docs",
      symbol: :invoices,
      available_proc: ->(event) { allowed_to?(:invoices?, event) }
    },
    {
      name: "Check deposits",
      path_proc: ->(event_id) { event_check_deposits_path(event_id:) },
      tooltip: "Deposit a check",
      icon: "cheque",
      symbol: :deposit_check,
      available_proc: ->(event) { allowed_to?(:index?, event.check_deposits.build) }
    },
    {
      section: "Spend",
      available_proc: ->(event) { allowed_to?(:card_overview?, event) || allowed_to?(:card_grant_overview?, event) || allowed_to?(:transfers?, event) || allowed_to?(:reimbursements?, event) || allowed_to?(:employees?, event) }
    },
    {
      name: "Cards",
      path_proc: ->(event_id) { event_cards_overview_path(event_id:) },
      tooltip: "Manage team HCB cards",
      icon: "card",
      data: { tour_step: "cards" },
      symbol: :cards,
      available_proc: ->(event) { allowed_to?(:card_overview?, event) }
    },
    {
      name: "Grants",
      path_proc: ->(event_id) { event_card_grant_overview_path(event_id:) },
      tooltip: "Manage card grants",
      icon: "bag",
      symbol: :card_grants,
      available_proc: ->(event) { allowed_to?(:card_grant_overview?, event) }
    },
    {
      name: "Transfers",
      path_proc: ->(event_id) { event_transfers_path(event_id:) },
      tooltip: "Send & transfer money",
      icon: "payment-transfer",
      symbol: :transfers,
      available_proc: ->(event) { allowed_to?(:transfers?, event) && !Flipper.enabled?(:payments_contractors_refresh_2026_06_26, event) }
    },
    {
      name: "Payments",
      path_proc: ->(event_id) { event_payments_path(event_id:) },
      tooltip: "Send & transfer money",
      icon: "payment-transfer",
      symbol: :payments,
      available_proc: ->(event) { allowed_to?(:payments?, event) }
    },
    {
      name: "Contractors",
      path_proc: ->(event_id) { event_contractors_path(event_id:) },
      async_badge_proc: ->(event) { event_contractors_pending_review_icon_path(event) },
      tooltip: "Manage payroll",
      icon: "person-badge",
      symbol: :contractors,
      beta: true,
      available_proc: ->(event) { allowed_to?(:contractors?, event) }
    },
    {
      name: "Reimbursements",
      path_proc: ->(event_id) { event_reimbursements_path(event_id:) },
      async_badge_proc: ->(event) { event_reimbursements_pending_review_icon_path(event) },
      tooltip: "Reimburse team members & volunteers",
      icon: "reimbursement",
      symbol: :reimbursements,
      available_proc: ->(event) { allowed_to?(:reimbursements?, event) }
    },
    {
      section: "",
      available_proc: ->(event) { allowed_to?(:team?, event) || allowed_to?(:promotions?, event) || allowed_to?(:g_suite_overview?, event) || allowed_to?(:documentation?, event) || allowed_to?(:sub_organizations?, event) }
    },
    {
      name: "Team",
      path_proc: ->(event_id) { event_team_path(event_id:) },
      tooltip: "Manage your team",
      icon: "people-2",
      symbol: :team,
      available_proc: ->(event) { allowed_to?(:team?, event) }
    },
    {
      name: "Perks",
      path_proc: ->(event_id) { event_promotions_path(event_id:) },
      tooltip: "Receive promos & discounts",
      dynamic_tooltip: ->(event) { !allowed_to?(:promotions?, event) ? "Your account isn't eligible to receive promos & discounts" : "Receive promos & discounts" },
      icon: "perks",
      data: { tour_step: "perks" },
      symbol: :promotions,
      available_proc: ->(event) { allowed_to?(:promotions?, event) }
    },
    {
      name: "Google Workspace",
      path_proc: ->(event_id) { event_g_suite_overview_path(event_id:) },
      tooltip: "Manage domain Google Workspace",
      dynamic_tooltip: lambda do |event|
        if !allowed_to?(:g_suite_overview?, event)
          "Your organization isn't eligible for Google Workspace."
        else
          if event.g_suites.any?
            "Manage domain Google Workspace"
          else
            Flipper.enabled?(:google_workspace, event) ? "Set up domain Google Workspace" : "Register for Google Workspace Waitlist"
          end
        end
      end,
      icon: "google",
      symbol: :google_workspace,
      available_proc: ->(event) { allowed_to?(:g_suite_overview?, event) }
    },
    {
      name: "Documents",
      path_proc: ->(event_id) { event_documents_path(event_id:) },
      tooltip: "View legal documents and financial statements",
      icon: "docs",
      symbol: :documentation,
      available_proc: ->(event) { allowed_to?(:documentation?, event) }
    },
    {
      name: "Sub-organizations",
      path_proc: ->(event_id) { event_sub_organizations_path(event_id:) },
      tooltip: "Create & manage sub-organizations",
      icon: "channels",
      symbol: :sub_organizations,
      available_proc: ->(event) { allowed_to?(:sub_organizations?, event) }
    },
    {
      dropdown: "Settings",
      available_proc: ->(event) { allowed_to?(:edit?, event) },
      tooltip: "Edit organization settings",
      icon: "settings",
      dropdown_items: [
        {
          name: "Organization",
          path_proc: ->(event_id) { edit_event_path(event_id, tab: "details") },
          tooltip: "Edit organization details and visibility",
          symbol: :settings_details,
          available_proc: ->(event) { true },
        },
        {
          name: "Donations",
          path_proc: ->(event_id) { edit_event_path(event_id, tab: "donations") },
          tooltip: "Edit donation page, goals, and tiers",
          symbol: :settings_donations,
          available_proc: ->(event) { event.approved? && event.plan.donations_enabled? }
        },
        {
          name: "Reimbursements",
          path_proc: ->(event_id) { edit_event_path(event_id, tab: "reimbursements") },
          tooltip: "Edit reimbursement page and review requirements",
          symbol: :settings_reimbursements,
          available_proc: ->(event) { event.approved? && event.plan.reimbursements_enabled? }
        },
        {
          name: "Card grants",
          path_proc: ->(event_id) { edit_event_path(event_id, tab: "card_grants") },
          tooltip: "Edit card grant default settings, restrictions, and support",
          symbol: :settings_card_grants,
          available_proc: ->(event) { event.approved? && event.plan.card_grants_enabled? },
        },
        {
          name: "Tags",
          path_proc: ->(event_id) { edit_event_path(event_id, tab: "tags") },
          tooltip: "Manage transaction tags",
          symbol: :settings_tags,
          available_proc: ->(event) { true }
        },
        {
          name: "Affiliations",
          path_proc: ->(event_id) { edit_event_path(event_id, tab: "affiliations") },
          tooltip: "Update organization affiliations",
          symbol: :settings_affiliations,
          available_proc: ->(event) { true }
        },
        {
          name: "Integrations",
          path_proc: ->(event_id) { edit_event_path(event_id, tab: "integrations") },
          tooltip: "Setup and manage integrations with HCB",
          symbol: :settings_integrations,
          available_proc: ->(event) { true }
        },
        {
          name: "Feature previews",
          path_proc: ->(event_id) { edit_event_path(event_id, tab: "features") },
          tooltip: "Enable new HCB features",
          symbol: :settings_features,
          available_proc: ->(event) { true }
        },
        {
          name: "Audit log",
          path_proc: ->(event_id) { edit_event_path(event_id, tab: "audit_log") },
          tooltip: "View all organization activity",
          symbol: :settings_audit_log,
          available_proc: ->(event) { true }
        },
        {
          name: "Admin",
          path_proc: ->(event_id) { edit_event_path(@event, tab: "admin") },
          symbol: :settings_admin,
          available_proc: ->(event) { true },
          adminTool: true
        }
      ]
    }
  ].freeze

  # Dots in place of an account detail: either it's hidden until someone clicks
  # the eye, or it hasn't been generated yet and `length` is how long it will be.
  def masked_account_detail(value, length)
    "•" * (value.present? ? value.length : length)
  end

  def events_nav(event = @event, selected: nil)
    NAV_ITEMS.select { |i| instance_exec(event, &i[:available_proc]) }.map do |item|
      item.dup.tap do |h|
        if h[:dropdown].present?
          h[:dropdown_items] = h[:dropdown_items].select { |i| instance_exec(event, &i[:available_proc]) }.map do |dropdown_item|
            dropdown_item[:selected] = dropdown_item[:symbol] == selected if dropdown_item[:symbol].present?
            dropdown_item[:path] = instance_exec(event.slug, &dropdown_item[:path_proc]) if dropdown_item[:path_proc].present?

            dropdown_item
          end
          h[:selected] = h[:dropdown_items].any? { |i| i[:selected] }
        else
          h[:selected] = h[:symbol] == selected if h[:symbol].present?
        end

        h[:path] = instance_exec(event.slug, &h[:path_proc]) if h[:path_proc].present?
        h[:async_badge] = instance_exec(event, &h[:async_badge_proc]) if h[:async_badge_proc].present?
        h[:tooltip] = instance_exec(event, &h[:dynamic_tooltip]) if h[:dynamic_tooltip].present?
      end
    end
  end

  def dock_item(name, url = nil, icon: nil, tooltip: nil, async_badge: nil, disabled: false, selected: false, admin: false, beta: false, **options)
    icon_tag = icon.present? ? inline_icon(icon, size: 32) : nil
    badge_tag = async_badge.present? ? turbo_frame_tag(async_badge, src: async_badge, data: { controller: "cached-frame", action: "turbo:frame-render->cached-frame#cache" }) : nil

    icon_wrapper =
      if icon_tag || badge_tag
        content_tag(:div, class: "dock__item-icon-wrapper") do
          safe_join([icon_tag, badge_tag].compact)
        end
      end

    children = []
    children << icon_wrapper if icon_wrapper
    children << tag.span(name, class: "dock__item-label")
    children << tag.span("BETA", class: "badge bg-info text-xs ml-3") if beta
    children = safe_join(children)

    if admin && !auditor_signed_in?
      return ""
    end

    link_to children, (disabled ? nil : url), options.merge(
      class: "dock__item #{"tooltipped tooltipped--e" if tooltip} #{"disabled" if disabled} #{"admin-tools" if admin}",
      'aria-label': tooltip,
      'aria-current': selected ? "page" : "false",
      'aria-disabled': disabled ? "true" : "false",
    )
  end

  def transaction_memo(tx)
    # needed to handle mock data in playground mode
    if tx.local_hcb_code.method(:memo).parameters.empty?
      tx.local_hcb_code.memo
    else
      tx.local_hcb_code.memo(event: @event)
    end
  end

  def show_org_switcher?
    signed_in? && current_user.events.not_hidden.count > 1
  end

  def check_filters?(filter_options, params)
    filter_options.any? { |opt| active_filter_params(opt, params).any? }
  end

  # Param keys for this filter option that currently have a value. Range filters
  # can have up to two (e.g. both "after" and "before" on a date range).
  def active_filter_params(filter_option, params)
    keys = case filter_option[:type]
           when "date_range"
             ["#{filter_option[:key_base]}_after", "#{filter_option[:key_base]}_before"]
           when "amount_range"
             ["#{filter_option[:key_base]}_greater_than", "#{filter_option[:key_base]}_less_than"]
           else
             [filter_option[:key].to_s]
           end

    keys.select { |key| params[key].present? }
  end

  # Resolves an applied filter value to the label shown for it in the filter
  # dropdown. Both the dropdown and the chips use this so they can't disagree
  # about how a value is spelled.
  def filter_option_label(filter_option, value)
    labels = Array(filter_option[:options]).to_h do |option|
      option.is_a?(Array) ? [option.last.to_s, option.first] : [option.to_s, option.humanize]
    end

    labels[value.to_s] || value.to_s.humanize
  end

  def validate_filter_options(filter_options, params)
    filter_options.each do |opt|
      case opt[:type]
      when "date_range"
        validate_date_range(opt[:key_base], params)
      when "amount_range"
        validate_amount_range(opt[:key_base], params)
      end
    end
  end

  def hq_without_reader_access?(event)
    event.id == EventMappingEngine::EventIds::HACK_CLUB_HQ && !OrganizerPosition.role_at_least?(current_user, event, :reader)
  end

  def auto_discover_feed(event)
    if event.announcements.any?
      content_for :head do
        auto_discovery_link_tag :atom, event_feed_url(event, format: :atom), title: "Announcements for #{event.name}"
      end
    end
  end

  private

  def validate_date_range(base, params)
    less = params["#{base}_after"]
    greater = params["#{base}_before"]
    return unless less.present? && greater.present?

    begin
      less_date = Date.parse(less)
      greater_date = Date.parse(greater)
      if greater_date < less_date
        flash[:error] = "Invalid date range: 'after' date is greater than 'before' date"
      end
    rescue ArgumentError
      flash[:error] = "Invalid date format"
    end
  end

  def validate_amount_range(base, params)
    less = params["#{base}_less_than"]
    greater = params["#{base}_greater_than"]
    return unless less.present? && greater.present?

    if greater.to_f > less.to_f
      flash[:error] = "Invalid amount range: minimum is greater than maximum"
    end
  end


  # The feature previews card for the organization-wide two-factor
  # authentication requirement (see Event::TwoFactorAuthenticationRequirement).

  # Why the current user can't toggle the requirement, or nil if they can.
  def two_factor_authentication_requirement_disabled_reason(event)
    return nil if allowed_to?(:toggle_two_factor_authentication_requirement?, event)

    if !OrganizerPosition.exists?(event:, user: current_user, is_signee: true)
      "Only a contract signee or HCB staff can change this setting."
    else
      "Enable two-factor authentication on your own account first."
    end
  end

  def two_factor_authentication_requirement_footer(event)
    who_can_change = "Only a contract signee with two-factor authentication enabled on their account (or HCB staff) can"
    deadline = event.two_factor_authentication_deadline
    enable_link = ->(text) { link_to(text, settings_security_path, data: { turbo_action: "advance" }) }

    if deadline.present?
      status =
        if deadline.past?
          "Members without two-factor authentication don't have access until they enable it on their account."
        elsif !current_user.use_two_factor_authentication?
          "#{enable_link.call("Enable two-factor authentication")} before #{format_datetime deadline} to keep your access."
        else
          "Members without two-factor authentication have until #{format_datetime deadline} to enable it."
        end
      "Required since #{format_date event.two_factor_authentication_required_at}. #{status} #{who_can_change} turn this off."
    elsif two_factor_authentication_requirement_disabled_reason(event) == "Enable two-factor authentication on your own account first."
      "To enable this requirement, #{enable_link.call("enable two-factor authentication")} on your own account first."
    else
      "#{who_can_change} change this setting."
    end
  end

end
