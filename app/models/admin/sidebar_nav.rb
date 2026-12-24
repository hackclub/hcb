# frozen_string_literal: true

module Admin
  # The nav for the sidebar admin layout (`Admin::SidebarLayout::FLAG`).
  # Replaces `Admin::Nav` once the flag is on for everyone.
  class SidebarNav
    include Rails.application.routes.url_helpers
    prepend MemoWise

    class Section
      prepend MemoWise
      attr_reader(:name, :items, :icon)

      def initialize(name:, items:, icon: nil)
        @name = name
        @items = items
        @icon = icon
      end

      def active?
        items.any?(&:active?)
      end

      memo_wise(:active?)

      def task_sum
        items.sum { |item| item.count || 0 }
      end

      memo_wise(:task_sum)

      # Whether any item counts tasks, so the section shows their sum (doesn't
      # run the count queries).
      def task_counts?
        items.any?(&:task_count?)
      end

    end

    class Group
      attr_reader(:name, :sections)

      def initialize(name:, sections:)
        @name = name
        @sections = sections
      end

    end

    class Item
      attr_reader(:name, :path, :icon)

      def initialize(name:, path:, count: nil, total: nil, active: false, icon: nil)
        @name = name
        @path = path
        @icon = icon
        @count_lambda = count
        @total_lambda = total
        @active = active
      end

      def count
        @count ||= @count_lambda&.call
      end

      # A size for reference (how many organizations there are), not work
      # waiting on an admin, so it stays out of the sidebar and the section's
      # task sum; only the item's pinned homepage tile shows it.
      # Cached briefly: the nav loads on every admin page, and some of these
      # count large tables.
      def total
        return @total if defined?(@total)

        @total = @total_lambda && Rails.cache.fetch(["admin/nav/total", name, path], expires_in: 10.minutes) { @total_lambda.call }
      end

      # Whether this item shows a total (doesn't run the count query).
      def total?
        !@total_lambda.nil?
      end

      def active?
        @active
      end

      # Which item a pin stored in the browser refers to. Matches the ids the
      # old admin tools cards used, so pins made there carry over.
      def pin_id
        "card-#{name.parameterize}"
      end

      # Whether this item shows a task count (doesn't run the count query).
      def task_count?
        !@count_lambda.nil?
      end

    end

    # Cached briefly: the nav loads on every admin page, and these scan large
    # tables. Also used by `Admin::Nav` and the old admin tools page.
    def self.unmapped_canonical_transactions_count
      Rails.cache.fetch("admin/nav/unmapped_canonical_transactions_count", expires_in: 5.minutes) do
        CanonicalTransaction.not_stripe_top_up.unmapped.count
      end
    end

    def self.unmapped_ledger_items_count
      Rails.cache.fetch("admin/nav/unmapped_ledger_items_count", expires_in: 5.minutes) do
        Ledger::Item.unmapped.count
      end
    end

    # `current_path` marks Home as the current page, since the homepage has no
    # title to match.
    def initialize(page_title:, current_path: nil)
      @page_title = page_title
      @current_path = current_path
    end

    # The link above the groups. The homepage is served at both /admin and
    # /admin/home.
    def home
      Item.new(
        name: "Home",
        path: home_admin_index_path,
        icon: "home",
        active: current_path&.chomp("/").in?([admin_index_path, home_admin_index_path])
      )
    end

    memo_wise(:home)

    def groups
      [
        Group.new(
          name: "Money",
          sections: [
            incoming_money,
            spending,
            ledger,
            cards,
            financials
          ]
        ),
        Group.new(
          name: "Organizations & People",
          sections: [
            organizations,
            payroll,
            users,
            documents,
            leaderboards
          ]
        )
      ]
    end

    memo_wise(:groups)

    def sections
      groups.flat_map(&:sections)
    end

    memo_wise(:sections)

    # The links under "Resources", rendered by the layout rather than the lazy
    # nav frame since they have no counts.
    def resources
      [
        make_item(name: "Flipper", path: flipper_path, icon: "flag"),
        make_item(name: "Blazer", path: blazer_path, icon: "analytics")
      ]
    end

    memo_wise(:resources)

    # Every sidebar link that can be pinned to the admin homepage.
    def pinnable_items
      sections.flat_map(&:items) + resources
    end

    memo_wise(:pinnable_items)

    def active_section
      sections.find(&:active?)
    end

    memo_wise(:active_section)

    private

    attr_reader(:page_title, :current_path)

    def normalize_string(str)
      str.to_s.downcase.gsub(" ", "")
    end

    def normalized_page_title
      @normalized_page_title ||= normalize_string(page_title)
    end

    # `match_title` lets an item carry a short sidebar label while still
    # highlighting for a longer page title (e.g. "New Teenagers" under
    # Leaderboards vs. "New Teenagers Leaderboard"), or for several pages.
    def make_item(name:, match_title: name, **properties)
      Item.new(
        name:,
        **properties,
        active: Array(match_title).any? { |title| normalize_string(title) == normalized_page_title }
      )
    end

    def spending
      Section.new(
        name: "Expenses",
        icon: "door-leave",
        items: [
          make_item(
            name: "ACH Transfers",
            path: ach_admin_index_path,
            count: ->{ AchTransfer.pending.count }
          ),
          make_item(
            name: "Checks",
            path: increase_checks_admin_index_path,
            count: ->{ IncreaseCheck.pending.count }
          ),
          make_item(
            name: "Disbursements",
            path: disbursements_admin_index_path,
            count: ->{ Disbursement.reviewing.count }
          ),
          make_item(
            name: "Wires",
            path: wires_admin_index_path,
            count: ->{ Wire.pending.count }
          ),
          make_item(
            name: "Wire Lookup",
            path: wire_lookup_admin_index_path
          ),
          make_item(
            name: "Wise Transfers",
            path: wise_transfers_admin_index_path,
            count: ->{ WiseTransfer.pending.count }
          ),
          # Not in the old nav; its process screen's back link was the only way to the list.
          make_item(
            name: "PayPal Transfers",
            path: paypal_transfers_admin_index_path
          ),
          make_item(
            name: "Reimbursements",
            path: reimbursements_admin_index_path,
            count: ->{ Reimbursement::Report.reimbursement_requested.count }
          ),
          make_item(
            name: "Payments",
            path: admin_payments_path,
            count: ->{ Payment.under_review.count }
          )
        ]
      )
    end

    def ledger
      Section.new(
        name: "Ledger",
        icon: "card-list",
        items: [
          make_item(
            name: "Ledger",
            path: ledger_admin_index_path,
            count: ->{ self.class.unmapped_canonical_transactions_count }
          ),
          make_item(
            name: "Pending Ledger",
            path: pending_ledger_admin_index_path,
            total: ->{ CanonicalPendingTransaction.unsettled.count }
          ),
          make_item(
            name: "Ledger Items",
            path: ledger_items_admin_index_path,
            count: ->{ self.class.unmapped_ledger_items_count }
          ),
          make_item(
            name: "Raw Transactions",
            path: raw_transactions_admin_index_path,
            count: ->{ RawCsvTransaction.unhashed.count }
          ),
          make_item(
            name: "Intrafi Transactions",
            path: raw_intrafi_transactions_admin_index_path
          ),
          make_item(
            name: "HCB Codes",
            path: hcb_codes_admin_index_path
          ),
          make_item(
            name: "Unknown Merchants",
            path: unknown_merchants_admin_index_path
          ),
          make_item(
            name: "Audits",
            path: admin_ledger_audits_path,
            count: ->{ Admin::LedgerAudit.pending.count }
          ),
        ]
      )
    end

    def incoming_money
      Section.new(
        name: "Revenue",
        icon: "door-enter",
        items: [
          make_item(
            name: "Donations",
            path: donations_admin_index_path
          ),
          make_item(
            name: "Recurring Donations",
            path: recurring_donations_admin_index_path,
            total: ->{ RecurringDonation.active.count }
          ),
          make_item(
            name: "Invoices",
            path: invoices_admin_index_path
          ),
          make_item(
            name: "Sponsors",
            path: sponsors_admin_index_path
          ),
          make_item(
            name: "Check Deposits",
            path: admin_check_deposits_path,
            count: ->{ CheckDeposit.unprocessed.count }
          )
        ]
      )
    end

    def organizations
      Section.new(
        name: "Organizations",
        icon: "event-check",
        items: [
          make_item(
            name: "Applications (HCB)",
            path: applications_admin_index_path,
            count: ->{ Event::Application.under_review.count }
          ),
          make_item(
            name: "Organizations",
            path: events_admin_index_path,
            total: ->{ Event.approved.count }
          ),
          make_item(
            name: "Event Groups",
            path: admin_event_groups_path
          ),
          make_item(
            name: "Organization Balances",
            path: balances_admin_index_path
          ),
          make_item(
            name: "OPDRs",
            match_title: ["OPDRs", "Deletion request"],
            path: organizer_position_deletion_requests_path,
            count: ->{ OrganizerPositionDeletionRequest.under_review.count }
          ),
          make_item(
            name: "Google Workspaces",
            path: google_workspaces_admin_index_path,
            count: ->{ GSuite.needs_ops_review.count }
          ),
          make_item(
            name: "Account Numbers",
            path: account_numbers_admin_index_path,
            total: ->{ Column::AccountNumber.count }
          )
        ]
      )
    end

    def payroll
      Section.new(
        name: "Payroll",
        icon: "person-badge",
        items: [
          make_item(
            name: "Contractors",
            path: admin_payroll_positions_path,
            count: ->{ Payroll::Position.under_review.count }
          ),
          make_item(
            name: "Legal Entities",
            path: admin_legal_entities_path
          ),
          make_item(
            name: "Tax Forms",
            path: admin_tax_forms_path
          ),
          make_item(
            name: "Tax1099 Import",
            match_title: "Tax1099 → TaxBandits import",
            path: new_admin_tax1099_import_path
          )
        ]
      )
    end

    def cards
      Section.new(
        name: "Cards",
        icon: "card",
        items: [
          make_item(
            name: "Stripe Cards",
            path: stripe_cards_admin_index_path
          ),
          make_item(
            name: "Card Designs",
            path: stripe_card_personalization_designs_admin_index_path
          )
        ]
      )
    end

    def documents
      Section.new(
        name: "Documents",
        icon: "docs",
        items: [
          make_item(
            name: "Common Documents",
            path: common_documents_path
          ),
          make_item(
            name: "Contracts",
            path: contracts_admin_index_path,
            total: ->{ Contract.count }
          ),
          make_item(
            name: "Receipts",
            path: receipts_admin_index_path
          )
        ]
      )
    end

    def financials
      Section.new(
        name: "Financials",
        icon: "bank-account",
        items: [
          make_item(
            name: "Bank Accounts",
            path: bank_accounts_admin_index_path,
            count: ->{ BankAccount.failing.count }
          ),
          make_item(
            name: "HCB Fees",
            path: bank_fees_admin_index_path,
            count: ->{ BankFee.in_transit_or_pending.count }
          ),
          make_item(
            name: "Fee Revenues",
            path: fee_revenues_admin_index_path
          ),
          make_item(
            name: "Column Statements",
            path: admin_column_statements_path
          )
        ]
      )
    end

    def users
      Section.new(
        name: "Users",
        icon: "people-2",
        items: [
          make_item(
            name: "Users",
            path: users_admin_index_path
          ),
          make_item(
            name: "Emails",
            path: emails_admin_index_path,
            total: ->{ Ahoy::Message.count }
          ),
          make_item(
            name: "Referral Programs",
            path: referral_programs_admin_index_path
          )
        ]
      )
    end

    def leaderboards
      Section.new(
        name: "Leaderboards",
        icon: "leader",
        items: [
          make_item(
            name: "Active Teenagers",
            match_title: "Active Teenagers Leaderboard",
            path: active_teenagers_leaderboard_admin_index_path
          ),
          make_item(
            name: "New Teenagers",
            match_title: "New Teenagers Leaderboard",
            path: new_teenagers_leaderboard_admin_index_path
          )
        ]
      )
    end

  end
end
