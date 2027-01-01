# frozen_string_literal: true

module StaticPagesHelper
  extend ActionView::Helpers::NumberHelper

  HOME_PRICING = JSON.parse(Rails.root.join("config/home_pricing.json").read, symbolize_names: true).freeze

  def home_pricing
    HOME_PRICING
  end

  def home_preset_costs(preset)
    raised = preset.fetch(:raised)
    {
      hcb: [raised * home_pricing[:hcbPercent] / 100],
      sponsor: home_pricing[:sponsorPercent].map { |rate| raised * rate / 100 },
      nonprofit: preset.values_at(:lean, :funderReady)
    }
  end

  def home_cost_range(amounts)
    amounts.map { |amount| number_to_currency(amount, precision: 0) }.join(" – ")
  end

  def marketing_home_path
    signed_in? ? home_path : root_path
  end

  # Admin tools that aren't in the admin sidebar's nav. Sections marked
  # `sidebar` show as a collapsed section at the bottom of the sidebar; the
  # rest show on the admin homepage.
  # Badges are procs so a page showing only some of them (the pinned cards)
  # runs only those cards' counts.
  def admin_extra_tool_sections
    [
      {
        title: "Airtable and external tools", pinned_label: "Airtable", sidebar: true, icon: "external", cards: [
          { name: "Applications (Airtable)", path: link_to_airtable_task(:bank_applications), async_badge: :pending_bank_applications_airtable },
          { name: "Disputes", path: link_to_airtable_task(:disputed_transactions), async_badge: :pending_disputed_transactions_airtable },
          { name: "Feedback", path: link_to_airtable_task(:feedback), async_badge: :pending_feedback_airtable },
          { name: "Identity verifications", path: "https://identity.hackclub.com/backend/verifications/pending", async_badge: :pending_identity_vault_verifications },
          { name: "Warehouse SKUs", path: link_to_airtable_task(:marketing_shipment_request) },
          { name: "Stickers", path: link_to_airtable_task(:stickers), async_badge: :pending_stickers_airtable },
          { name: "Hackathons", path: "https://dash.hackathons.hackclub.com/sign_in", async_badge: :pending_hackathons_airtable },
          { name: "1Password", path: link_to_airtable_task(:onepassword), async_badge: :pending_onepassword_airtable },
          { name: "Domains", path: link_to_airtable_task(:domains), async_badge: :pending_domains_airtable },
          { name: "The Event Helper", path: link_to_airtable_task(:theeventhelper), async_badge: :pending_theeventhelper_airtable },
          { name: "Google Workspace waitlist", path: link_to_airtable_task(:google_workspace_waitlist), async_badge: :pending_google_workspace_waitlist_airtable },
          { name: "Knowledgebase", path: "https://hack.af/hcb-knowledgebase" },
        ]
      },
      {
        title: "Old tools", sidebar: true, icon: "history", cards: [
          { name: "YSWS verification", path: link_to_airtable_task(:you_ship_we_ship), async_badge: :pending_you_ship_we_ship_airtable },
          { name: "PVSA", path: link_to_airtable_task(:pvsa), async_badge: :pending_pvsa_airtable },
          { name: "Negative organizations", path: negative_events_path },
          { name: "Google Workspace accounts", path: g_suite_accounts_path },
          { name: "Bookkeeping", path: bookkeeping_path },
          { name: "Emburse cards", path: emburse_cards_path },
          { name: "Emburse card requests", path: emburse_card_requests_path },
          { name: "Emburse transactions", path: emburse_transactions_path },
          { name: "Search by user", path: admin_search_path },
          { name: "Contacts", path: sponsors_path, id: "card-sponsors-old" },
          { name: "Bank accounts (Plaid)", path: bank_accounts_path, id: "card-bank-accounts-old" },
          { name: "Setup HCB", path: new_bank_account_path },
        ]
      },
    ].each do |section|
      section[:cards].each { |card| card[:id] ||= admin_tool_card_id(card[:name]) }
    end
  end

  # Everything that can be pinned to the admin homepage, by pin id: the
  # sidebar's links, then the tools that aren't in the sidebar.
  def admin_pinnable_cards(nav = Admin::SidebarNav.new(page_title: nil))
    # Pinned tiles name the sidebar section a link sits in, so links from
    # different places stay distinguishable.
    section_names = nav.sections.flat_map { |section| section.items.map { |item| [item, section.name] } }.to_h

    sidebar = nav.pinnable_items.map do |item|
      badge = if item.task_count?
                { badge: -> { item.count } }
              elsif item.total?
                { badge: -> { item.total }, subtle_badge: true }
              else
                {}
              end

      { id: item.pin_id, name: item.name, path: item.path, section: section_names.fetch(item, "Resources"), **badge }
    end

    tools = admin_extra_tool_sections.flat_map do |section|
      section[:cards].map { |card| card.merge(section: section[:pinned_label] || section[:title]) }
    end

    (sidebar + tools).index_by { |card| card[:id] }
  end

  # The pinned ids, which the admin-pins controller mirrors from localStorage
  # into a cookie so pages render with their pins instead of loading them after.
  def admin_pinned_ids
    @admin_pinned_ids ||= cookies[:admin_pins].to_s.split(",").uniq
  end

  # The pinned cards, in the order they were pinned. Defaults to the pins
  # cookie's ids; the pinned_cards action passes the ids the page asked for.
  def admin_pinned_cards(ids = admin_pinned_ids)
    ids = ids.uniq
    return [] if ids.empty?

    cards = admin_pinnable_cards
    ids.filter_map { |id| cards[id] }
  end

  # The pinned cards to list under "Admin" in the signed-in user's sidebar
  # (users/_nav). The pins cookie outlives admin access and the flag, so both
  # are checked here.
  def users_nav_admin_pins
    return [] unless Admin::SidebarLayout.enabled_for?(current_user) && allowed_to?(:view_admin_pins?, :staff)

    admin_pinned_cards
  end

  # The badge on a pinned tile (admin/index/_pinned_tile): the card's count,
  # badged like the sidebar's, or its async badge.
  def admin_pinned_tile_badge(card)
    count = card[:badge].respond_to?(:call) ? card[:badge].call : card[:badge]
    if !count.nil?
      badge_for count, class: "h-fit shrink-0 #{card[:subtle_badge] || count == 0 ? "bg-muted" : "bg-success"}"
    elsif card[:async_badge].present?
      turbo_frame_tag card[:async_badge], src: admin_task_size_path(task_name: card[:async_badge]), class: "shrink-0" do
        badge_for "⏳", class: "bg-muted h-fit"
      end
    end
  end

  def admin_tool_card_id(name)
    "card-#{name.parameterize}"
  end

  def admin_tool_card(card)
    card_to card[:name], card[:path], **card.slice(:badge, :async_badge, :subtle_badge),
            id: card[:id], pin_id: card[:id]
  end

  # The pin toggle on admin sidebar links and admin tool cards. It sits inside
  # the link, so its click (or Enter/Space, as it's focusable) is prevented from
  # following it. The server renders its state in aria-pressed, which the
  # admin-pins controller keeps up to date; .admin-pin styles both states.
  def admin_pin_icon(id, **options)
    inline_icon("pin", size: 24, **options.except(:class),
                       class: class_names("admin-pin", options[:class]),
                       tabindex: 0,
                       role: "button",
                       "aria-pressed" => admin_pinned_ids.include?(id).to_s,
                       # A string key, as inline_icon only skips aria-hidden for one.
                       "aria-label" => "Pin to the admin homepage",
                       "data-admin-pins-target": "pin",
                       "data-admin-pins-id-param": id,
                       "data-action": "click->admin-pins#pin:prevent:stop keydown.enter->admin-pins#pin:prevent:stop keydown.space->admin-pins#pin:prevent:stop")
  end

  # The pin toggle on an admin sidebar link, shown on the link's hover or focus.
  def admin_sidebar_pin_icon(id)
    admin_pin_icon(id, size: 20, class: "shrink-0 transition-opacity opacity-0 group-hover:opacity-100 group-focus-visible:opacity-100")
  end

  def card_to(name, path, **options)
    options[:badge] = options[:badge].call if options[:badge].respond_to?(:call)

    badge = if options[:badge].present?
              badge_for(options[:badge], class: options[:subtle_badge].present? || options[:badge] == 0 ? "bg-muted h-fit" : "bg-accent h-fit")
            elsif options[:async_badge].present?
              turbo_frame_tag options[:async_badge], src: admin_task_size_path(task_name: options[:async_badge]) do
                badge_for "⏳", class: "bg-muted"
              end
            else
              content_tag(:div, "") # Empty div if no badge is present
            end
    id = options[:id] || admin_tool_card_id(name)
    pin = if Admin::SidebarLayout.enabled_for?(current_user)
            admin_pin_icon(options[:pin_id] || id, class: "pin transition-opacity group-hover:opacity-100 absolute top-0 right-0 opacity-0")
          else
            # The old admin tools page pins with its own controller.
            inline_icon("pin", class: "pin transition-opacity group-hover:opacity-100 absolute top-0 right-0 opacity-0", size: 24, "data-admin-tools-pinned-cards-target": "pin", "data-action": "click->admin-tools-pinned-cards#pin:prevent")
          end
    content_tag(:div, id:, class: "group relative") do
      link_to content_tag(:div,
                          [
                            content_tag(:strong, sanitize(name), class: "card-name"),
                            pin,
                            content_tag(:span, "", style: "flex-grow: 1"),
                            badge,
                            inline_icon("view-forward", size: 24, class: "ml-1 -mr-2 muted fill-current")
                          ].join.html_safe,
                          class: "card card--hover flex justify-between items-center"),
              path, class: "link-reset", method: options[:method]
    end
  end

  def flavor_text
    FlavorTextService.new(user: current_user).generate
  end

  def link_to_airtable_task(task_name)
    airtable_info[task_name][:destination]
  end

  def airtable_info
    {
      bank_applications: {
        id: "apppALh5FEOKkhjLR",
        table: "Events",
        query: { filterByFormula: "OR(Status='⭐️ New Application', Status='Applied - Approved', Status='Applied - Need Rejection')" },
        destination: "https://airtable.com/tblctmRFEeluG4do7/viwGhv19cV1ZRj61a"
      },
      stickers: {
        id: "appEzv7w2IBMoxxHe",
        table: "Bank%20Stickers",
        query: { filterByFormula: "Status='Pending'" },
        destination: "https://airtable.com/tblyhkntth4OyQxiO/viwHcxhOKMZnPXUUU"
      },
      domains: {
        id: "appEzv7w2IBMoxxHe",
        table: "Domains",
        query: { filterByFormula: "Status='Pending'" },
        destination: "https://airtable.com/tbl22cXd3Bo9uo0wp/viwcnZyoctJTFGVY2"
      },
      onepassword: {
        id: "appEzv7w2IBMoxxHe",
        table: "1Password",
        query: { filterByFormula: "Status='Pending'" },
        destination: "https://airtable.com/tblcHEZyos3V9DoeI/viwSapKZ8C4ByBuqT"
      },
      pvsa: {
        id: "appEzv7w2IBMoxxHe",
        table: "PVSA%20Order",
        query: { filterByFormula: "Status='Pending'" },
        destination: "https://airtable.com/tbl4ffIbyaEa2fIYW/viw2OPTziXEqOpaLA"
      },
      theeventhelper: {
        id: "appEzv7w2IBMoxxHe",
        table: "Event%20Insurance",
        query: { filterByFormula: "Status='Pending'" },
        destination: "https://airtable.com/tblWlQxkf6L7mEjC4/viwzbku7oWsw5GFEa"
      },
      wire_transfers: {
        id: "appEzv7w2IBMoxxHe",
        table: "Wire%20Transfers",
        query: { filterByFormula: "Status='Pending'" },
        destination: "https://airtable.com/tbloFbH16HI7t3mfG/viwzgt8VLHOC82m8n"
      },
      disputed_transactions: {
        id: "appEzv7w2IBMoxxHe",
        table: "Disputed%20Transactions",
        query: { filterByFormula: "Status='Pending'" },
        destination: "https://airtable.com/appEzv7w2IBMoxxHe/tblTqbwz5AUkzOcVb"
      },
      feedback: {
        id: "appEzv7w2IBMoxxHe",
        table: "Feedback",
        query: { filterByFormula: "Status='Pending'" },
        destination: "https://airtable.com/tblOmqLjWtJZWXn4O/viwuk2j4xsKJo5EqA"
      },
      google_workspace_waitlist: {
        id: "appEzv7w2IBMoxxHe",
        table: "Google%20Workspace%20Waitlist",
        query: { filterByFormula: "Status='Pending'" },
        destination: "https://airtable.com/appEzv7w2IBMoxxHe/tbl9CkfZHKZYrXf1T/viwgfJvrrD9Jn9VLj"
      },
      you_ship_we_ship: {
        id: "appre1xwKlj49p0d4",
        table: "Users",
        query: { filterByFormula: "{Verification Status}='Unknown'" },
        destination: "https://airtable.com/appre1xwKlj49p0d4/tbl2Q2aCWqyBGi9mj/viwVYhUQYyNJOi0EH"
      },
      marketing_shipment_request: {
        id: "appK53aN0fz3sgJ4w",
        table: "tblvSJMqoXnQyN7co",
        destination: "https://airtable.com/appK53aN0fz3sgJ4w/tblvSJMqoXnQyN7co/viwk107ZoZqAsFfRS"
      }
    }
  end

  def render_permissions(permissions, depth = 0)
    colspan = OrganizerPosition.roles.size + 1

    capture do
      permissions.each_with_index do |(k, v), i|

        # Nested title (for feature groups)
        if v.is_a?(Hash)
          concat(content_tag(:tr) do
            content_tag(:th, colspan:, class: "h#{depth + 2} whitespace-normal #{"pt3" unless i.zero?}", style: "--perm-depth: #{depth}") do
              concat k

              if v[:_preface]
                concat content_tag(:span, v[:_preface], class: "muted regular block mt-0.5 sm:inline sm:pl-4 h5")
              end
            end
          end)

          concat render_permissions(v, depth + 1)

        # Row for feature with permission icons
        elsif v.is_a?(Symbol)
          concat(content_tag(:tr) do
            concat content_tag(:th, k, class: "regular whitespace-normal", style: "--perm-depth: #{depth}")

            needed_role_num = OrganizerPosition.roles[v]

            OrganizerPosition.roles.each_value do |role_num|
              if role_num >= needed_role_num
                concat content_tag(:td, "✅", class: "text-center")
              else
                concat content_tag(:td, "❌", class: "text-center")
              end
            end
          end)
        end

      end
    end
  end
end
