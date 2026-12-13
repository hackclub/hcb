# frozen_string_literal: true

module StaticPagesHelper
  extend ActionView::Helpers::NumberHelper

  # Admin tools that aren't in the admin sidebar's nav. Sections marked
  # `sidebar` show as a collapsed section at the bottom of the sidebar; the
  # rest show on the admin homepage.
  # Badges are procs so a page showing only some of them (the pinned cards)
  # runs only those cards' counts.
  def admin_extra_tool_sections
    [
      {
        title: "Airtable and external tools", sidebar: true, icon: "external", cards: [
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
    # Section links have no icon of their own, so pinned tiles show their section's.
    section_icons = nav.sections.flat_map { |section| section.items.map { |item| [item, section.icon] } }.to_h

    sidebar = nav.pinnable_items.map do |item|
      badge = if item.task_count?
                { badge: -> { item.count } }
              elsif item.total?
                { badge: -> { item.total }, subtle_badge: true }
              else
                {}
              end

      { id: item.pin_id, name: item.name, path: item.path, icon: item.icon || section_icons[item], **badge }
    end

    (sidebar + admin_extra_tool_sections.flat_map { |section| section[:cards] }).index_by { |card| card[:id] }
  end

  # The pinned ids, which the admin-pins controller mirrors from localStorage
  # into a cookie so pages render with their pins instead of loading them after.
  def admin_pinned_ids
    @admin_pinned_ids ||= cookies[:admin_pins].to_s.split(",").uniq
  end

  # The pinned cards, in the order they were pinned.
  def admin_pinned_cards(nav = Admin::SidebarNav.new(page_title: nil))
    return [] if admin_pinned_ids.empty?

    cards = admin_pinnable_cards(nav)
    admin_pinned_ids.filter_map { |id| cards[id] }
  end

  # A tool from admin_extra_tool_sections as a link in a collapsed sidebar
  # section. Its badge loads lazily, so it only runs once the section opens.
  def admin_sidebar_tool_link(card)
    badge = if card[:async_badge].present?
              turbo_frame_tag card[:async_badge], src: admin_task_size_path(task_name: card[:async_badge]), loading: :lazy, class: "ml-auto" do
                badge_for "⏳", class: "bg-muted h-fit"
              end
            end

    link_to card[:path], class: "dock__item group" do
      safe_join([
        content_tag(:span, card[:name], class: "dock__item-label flex-grow"),
        admin_pin_icon(card[:id], size: 20, class: "dock__pin shrink-0 transition-opacity opacity-0 group-hover:opacity-100 group-focus-visible:opacity-100"),
        badge
      ].compact)
    end
  end

  # A row in the admin homepage's Pinned card: the link's icon, its name, and
  # its count, badged like the sidebar's. The pin replaces the badge on hover, to unpin.
  def admin_pinned_tile(card)
    count = card[:badge].respond_to?(:call) ? card[:badge].call : card[:badge]
    badge = if !count.nil?
              badge_for count, class: "h-fit shrink-0 #{card[:subtle_badge] || count == 0 ? "bg-muted" : "bg-success"}"
            elsif card[:async_badge].present?
              turbo_frame_tag card[:async_badge], src: admin_task_size_path(task_name: card[:async_badge]), class: "shrink-0" do
                badge_for "⏳", class: "bg-muted h-fit"
              end
            end

    content_tag(:div, id: "pinned-#{card[:id]}", class: "group") do
      link_to card[:path], class: "link-reset flex items-center gap-3 p-2 rounded-lg transition-colors hover:text-inherit focus-visible:text-inherit hover:bg-black/5 dark:hover:bg-white/5 focus-visible:bg-black/5 dark:focus-visible:bg-white/5" do
        safe_join([
          content_tag(:span, inline_icon(card[:icon] || "link", size: 28, style: "padding: 0"),
                      class: "flex items-center justify-center shrink-0 w-10 h-10 rounded-lg bg-gray-100 dark:bg-neutral-700 text-muted"),
          content_tag(:span, card[:name], class: "flex-1 min-w-0 truncate font-medium"),
          # On hover the pin takes the badge's place, so it needs no space of its own.
          content_tag(:span, class: "relative shrink-0 flex items-center justify-end min-w-5 h-6") do
            safe_join([
              (content_tag(:span, badge, class: "flex transition-opacity group-hover:opacity-0 group-focus-within:opacity-0") if badge),
              content_tag(:span, admin_pin_icon(card[:id], size: 20),
                          class: "absolute right-0 top-1/2 -translate-y-1/2 flex opacity-0 transition-opacity group-hover:opacity-100 group-focus-within:opacity-100")
            ].compact)
          end
        ].compact)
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
  # the link, so its click is prevented from following it. Rendered in its
  # current state, matching the admin-pins controller's renderPin.
  def admin_pin_icon(id, **options)
    pinned = admin_pinned_ids.include?(id)
    classes = options.delete(:class).to_s.split
    classes = classes.map { |klass| klass == "opacity-0" ? "opacity-100" : klass } if pinned
    style = ["fill: currentColor", options.delete(:style)].compact.join("; ")

    inline_icon("pin", size: 24, **options,
                       class: classes.join(" "),
                       color: pinned ? "orange" : "var(--muted)",
                       style:,
                       "data-admin-pins-target": "pin",
                       "data-admin-pins-id-param": id,
                       "data-action": "click->admin-pins#pin:prevent:stop",
                       role: "button",
                       "aria-label": pinned ? "Unpin from the admin homepage" : "Pin to the admin homepage")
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
    capture do
      permissions.each_with_index do |(k, v), i|

        # Nested title (for feature groups)
        if v.is_a?(Hash)
          concat(content_tag(:tr) do
            content_tag(:th, class: "h#{depth + 2} #{"pt3" unless i.zero?}", style: "padding-left: #{depth * 2}rem") do
              concat k

              if v[:_preface]
                concat content_tag(:span, v[:_preface], class: "muted regular pl2 h5")
              end
            end
          end)

          concat render_permissions(v, depth + 1)

        # Row for feature with permission icons
        elsif v.is_a?(Symbol)
          concat(content_tag(:tr) do
            concat content_tag(:th, k, class: "regular", style: "padding-left: #{depth * 2}rem")

            needed_role_num = OrganizerPosition.roles[v]

            OrganizerPosition.roles.each_value do |role_num|
              if role_num >= needed_role_num
                concat content_tag(:td, "✅")
              else
                concat content_tag(:td, "❌")
              end
            end
          end)
        end

      end
    end
  end
end
