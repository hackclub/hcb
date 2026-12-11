# frozen_string_literal: true

module StaticPagesHelper
  extend ActionView::Helpers::NumberHelper

  # The admin tool cards, grouped into the sections the admin tools page shows.
  # Badges are procs so a page showing only a few cards (the pinned cards on
  # the admin homepage) runs only those cards' counts.
  def admin_tool_sections
    [
      {
        title: "Tasks", grid_id: "task-grid", cards: [
          { name: "Applications (Airtable)", path: link_to_airtable_task(:bank_applications), async_badge: :pending_bank_applications_airtable },
          { name: "Ledger", path: ledger_admin_index_path, badge: -> { CanonicalTransaction.not_stripe_top_up.unmapped.count } },
          { name: "ACH transfers", path: ach_admin_index_path, badge: -> { AchTransfer.pending.count } },
          { name: "Checks", path: increase_checks_admin_index_path, badge: -> { IncreaseCheck.pending.count } },
          { name: "Check deposits", path: admin_check_deposits_path, badge: -> { CheckDeposit.unprocessed.count } },
          { name: "Wires", path: wires_admin_index_path, badge: -> { Wire.pending.count } },
          { name: "Wise transfers", path: wise_transfers_admin_index_path, badge: -> { WiseTransfer.pending.count } },
          { name: "Disbursements", path: disbursements_admin_index_path, badge: -> { Disbursement.reviewing.count } },
          { name: "Reimbursements", path: reimbursements_admin_index_path, badge: -> { Reimbursement::Report.reimbursement_requested.count } },
          { name: "OPDRs", path: organizer_position_deletion_requests_path, badge: -> { OrganizerPositionDeletionRequest.under_review.count } },
          { name: "Disputes", path: link_to_airtable_task(:disputed_transactions), async_badge: :pending_disputed_transactions_airtable },
          { name: "Feedback", path: link_to_airtable_task(:feedback), async_badge: :pending_feedback_airtable },
          { name: "Warehouse SKUs", path: link_to_airtable_task(:marketing_shipment_request) },
          { name: "Identity verifications", path: "https://identity.hackclub.com/backend/verifications/pending", async_badge: :pending_identity_vault_verifications },
        ]
      },
      {
        title: "Info", grid_id: "info-grid", cards: [
          { name: "Organizations", path: events_admin_index_path, badge: -> { Event.approved.count }, subtle_badge: true },
          { name: "Applications (HCB)", path: applications_admin_index_path, badge: -> { Event::Application.under_review.count } },
          { name: "Users", path: users_admin_index_path },
          { name: "Donations", path: donations_admin_index_path },
          { name: "Invoices", path: invoices_admin_index_path },
          { name: "Sponsors", path: sponsors_admin_index_path },
          { name: "Cards", path: stripe_cards_admin_index_path },
          { name: "Card designs", path: stripe_card_personalization_designs_admin_index_path },
          { name: "Emails", path: emails_admin_index_path, badge: -> { Ahoy::Message.count }, subtle_badge: true },
          { name: "Contracts", path: contracts_admin_index_path, badge: -> { Contract.count }, subtle_badge: true },
        ]
      },
      {
        title: "Perks", grid_id: "perks-grid", cards: [
          { name: "Google Workspaces", path: google_workspaces_admin_index_path, badge: -> { GSuite.needs_ops_review.count } },
          { name: "Stickers", path: link_to_airtable_task(:stickers), async_badge: :pending_stickers_airtable },
          { name: "Hackathons", path: "https://dash.hackathons.hackclub.com/sign_in", async_badge: :pending_hackathons_airtable },
          { name: "1Password", path: link_to_airtable_task(:onepassword), async_badge: :pending_onepassword_airtable },
          { name: "Domains", path: link_to_airtable_task(:domains), async_badge: :pending_domains_airtable },
          { name: "The Event Helper", path: link_to_airtable_task(:theeventhelper), async_badge: :pending_theeventhelper_airtable },
          { name: "Google Workspace waitlist", path: link_to_airtable_task(:google_workspace_waitlist), async_badge: :pending_google_workspace_waitlist_airtable },
        ]
      },
      {
        title: "Accounting", grid_id: "accounting-grid", cards: [
          { name: "Bank fees", path: bank_fees_admin_index_path, badge: -> { BankFee.in_transit_or_pending.count } },
          { name: "Fee revenues", path: fee_revenues_admin_index_path },
          { name: "Ledger audits", path: admin_ledger_audits_path, badge: -> { Admin::LedgerAudit.pending.count } },
          { name: "Organization balances", path: balances_admin_index_path },
          { name: "Column statements", path: admin_column_statements_path },
        ]
      },
      {
        title: "Other", grid_id: "other-grid", cards: [
          { name: "Common docs", path: common_documents_path },
          { name: "Flipper", path: flipper_path },
          { name: "Pending ledger", path: pending_ledger_admin_index_path, badge: -> { CanonicalPendingTransaction.unsettled.count } },
          { name: "Account numbers", path: account_numbers_admin_index_path, badge: -> { Column::AccountNumber.count }, subtle_badge: true },
          { name: "Recurring donations", path: recurring_donations_admin_index_path, badge: -> { RecurringDonation.active.count } },
        ]
      },
      {
        title: "Old cards", grid_id: "old-card-grid", collapsed: true, cards: [
          { name: "YSWS verification", path: link_to_airtable_task(:you_ship_we_ship), async_badge: :pending_you_ship_we_ship_airtable },
          { name: "PVSA", path: link_to_airtable_task(:pvsa), async_badge: :pending_pvsa_airtable },
          { name: "Organizations", path: events_path, id: "card-organizations-old" },
          { name: "Negative organizations", path: negative_events_path },
          { name: "Contacts", path: sponsors_path, id: "card-sponsors-old" },
          { name: "Google Workspace accounts", path: g_suite_accounts_path },
          { name: "Bookkeeping", path: bookkeeping_path },
          { name: "Emburse cards", path: emburse_cards_path },
          { name: "Emburse card requests", path: emburse_card_requests_path },
          { name: "Emburse transactions", path: emburse_transactions_path },
          { name: "Search by user", path: admin_search_path },
          { name: "Knowledgebase", path: "https://hack.af/hcb-knowledgebase" },
          { name: "Bank accounts", path: bank_accounts_path, id: "card-bank-accounts-old" },
          { name: "Setup HCB", path: new_bank_account_path },
          { name: "Bank accounts", path: bank_accounts_admin_index_path, badge: -> { BankAccount.failing.count } },
          { name: "HCB codes", path: hcb_codes_admin_index_path },
          { name: "Raw transactions", path: raw_transactions_admin_index_path, badge: -> { RawCsvTransaction.unhashed.count } },
        ]
      },
    ].each do |section|
      section[:cards].each { |card| card[:id] ||= admin_tool_card_id(card[:name]) }
    end
  end

  def admin_tool_card_id(name)
    "card-#{name.parameterize}"
  end

  def admin_tool_card(card)
    card_to card[:name], card[:path], **card.slice(:id, :badge, :async_badge, :subtle_badge)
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
    pin = inline_icon("pin", class: "pin transition-opacity group-hover:opacity-100 absolute top-0 right-0 opacity-0", size: 24, "data-admin-tools-pinned-cards-target": "pin", "data-action": "click->admin-tools-pinned-cards#pin:prevent")
    content_tag(:div, id: options[:id] || admin_tool_card_id(name), class: "group relative") do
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
