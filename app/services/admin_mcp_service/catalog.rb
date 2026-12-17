# frozen_string_literal: true

module AdminMcpService
  # Single source of truth for which PostgreSQL tables and columns Admin MCP may
  # discover and query. Fail-closed by default: tables must be listed in TABLES
  # to be queryable, and credential/ciphertext/secret columns are always excluded.
  module Catalog
    TableEntry = Data.define(:name, :domain, :description, :primary_key, :time_column, :url_template)

    # Tables containing credentials, auth tokens, sessions, raw inbound email,
    # storage keys, console history, or internal framework metadata. Never queryable.
    FORBIDDEN_TABLES = Set.new(%w[
                                 action_mailbox_inbound_emails
                                 active_storage_attachments
                                 active_storage_blobs
                                 active_storage_variant_records
                                 admin_mcp_audit_logs
                                 api_tokens
                                 ar_internal_metadata
                                 audits1984_audits
                                 blazer_audits
                                 blazer_checks
                                 blazer_dashboard_queries
                                 blazer_dashboards
                                 blazer_queries
                                 console1984_commands
                                 console1984_sensitive_accesses
                                 console1984_sessions
                                 console1984_users
                                 login_attempts
                                 login_codes
                                 logins
                                 oauth_access_grants
                                 oauth_applications
                                 oauth_device_grants
                                 schema_migrations
                                 user_backup_codes
                                 user_email_updates
                                 user_sessions
                                 user_totps
                                 versions
                                 webauthn_credentials
                               ]).freeze

    # Explicit plaintext credential/secret or encrypted non-Lockbox columns excluded
    # even on otherwise queryable tables. *_ciphertext, *_bidx, and ApplicationPolicy
    # `secret` fields are excluded automatically in addition to this list.
    FORBIDDEN_COLUMNS = {
      "ahoy_messages"       => Set.new(%w[content]).freeze,
      "ahoy_visits"         => Set.new(%w[visit_token visitor_token]).freeze,
      "donations"           => Set.new(%w[stripe_client_secret]).freeze,
      "g_suites"            => Set.new(%w[dkim_key verification_key]).freeze,
      "recurring_donations" => Set.new(%w[stripe_client_secret]).freeze,
      "users"               => Set.new(%w[webauthn_id]).freeze,
      "w9s"                 => Set.new(%w[url]).freeze
    }.freeze

    # Columns whose pg_stats most_common_vals should not be sampled in describe_table.
    SENSITIVE_SAMPLE_COLUMN = /email|phone|tel\z|address|name|memo|note|description|content|message|body|url|ip|tin|tax|birthday|date_of_birth|slug|secret|token|key|hash|account_number|routing|bic|iban|last4/i

    EMPTY_SET = Set.new.freeze

    def self.entry(name, domain, description, pk: "id", time: "created_at", url: nil)
      TableEntry.new(name:, domain:, description:, primary_key: pk, time_column: time, url_template: url)
    end

    TABLES = [
      # Organizations
      entry("events", "organizations", "Fiscally sponsored organizations (HCB calls orgs 'events'); check deleted_at IS NULL", url: "/{id}"),
      entry("event_affiliations", "organizations", "External program affiliations for organizations (e.g. FIRST)"),
      entry("event_applications", "organizations", "Incoming fiscal sponsorship applications"),
      entry("event_configurations", "organizations", "Per-organization feature and configuration settings"),
      entry("event_follows", "organizations", "Users following organizations"),
      entry("event_group_memberships", "organizations", "Join table linking organizations to event_groups"),
      entry("event_groups", "organizations", "Admin-managed groups of related organizations"),
      entry("event_plans", "organizations", "Fee/plan configurations assigned to organizations"),
      entry("event_reimbursement_reviewer_opt_ins", "organizations", "Organizers opted in to review reimbursements"),
      entry("event_scoped_tags", "organizations", "Tags scoped to specific organization hierarchies"),
      entry("event_scoped_tags_events", "organizations", "Join table linking event_scoped_tags to events", pk: nil, time: nil),
      entry("event_tags", "organizations", "Admin tags applied to organizations"),
      entry("event_tags_events", "organizations", "Join table linking event_tags to events", pk: nil, time: nil),
      entry("organizer_positions", "organizations", "User memberships and roles (manager/member/reader) on organizations; check deleted_at IS NULL"),
      entry("organizer_position_invites", "organizations", "Invitations for users to join an organization", url: "/invites/{id}"),
      entry("organizer_position_invite_links", "organizations", "Shareable join links for organizations"),
      entry("organizer_position_invite_requests", "organizations", "Requests submitted through invite links"),
      entry("organizer_position_deletion_requests", "organizations", "Requests to remove a user from an organization"),
      entry("organizer_position_spending_controls", "organizations", "Spending control policies on organizer positions"),
      entry("organizer_position_spending_control_allowances", "organizations", "Periodic allowances under organizer spending controls"),
      entry("contracts", "organizations", "Fiscal sponsorship and payroll contracts"),
      entry("contract_parties", "organizations", "Signers/parties associated with contracts"),
      entry("documents", "organizations", "Uploaded organization documents and tax/verification letters", url: "/documents/{id}"),
      entry("document_downloads", "organizations", "Audit records of document downloads"),
      entry("announcements", "organizations", "Announcements published to organizations or users", url: "/announcements/{id}"),
      entry("announcement_blocks", "organizations", "Content blocks inside announcements"),
      entry("friendly_id_slugs", "organizations", "Historical URL slugs for events and users"),
      entry("mailbox_addresses", "organizations", "Inbound HCB email addresses assigned to organizations"),
      entry("g_suites", "organizations", "Google Workspace domains provisioned for organizations", url: "/g_suites/{id}"),
      entry("g_suite_accounts", "organizations", "Google Workspace user accounts under a g_suite"),
      entry("g_suite_aliases", "organizations", "Email aliases on g_suite_accounts"),
      entry("g_suite_revocations", "organizations", "Scheduled or completed G Suite revocations"),
      entry("legal_entities", "organizations", "Legal entities (individuals/businesses) for payouts and tax forms"),
      entry("legal_entity_users", "organizations", "Users linked to legal_entities"),
      entry("legal_entity_payout_methods", "organizations", "Payout method configurations on legal_entities"),
      entry("referral_programs", "organizations", "Referral campaign definitions"),
      entry("referral_links", "organizations", "Referral links generated by users"),
      entry("referral_attributions", "organizations", "Attributions linking referred signups/orgs to referral_links"),

      # Users
      entry("users", "users", "HCB user accounts including staff access_level (0=user, 1=admin, 2=superadmin, 3=auditor)", url: "/users/{id}/admin"),
      entry("user_seen_at_histories", "users", "Historical user activity timestamps"),
      entry("user_payout_method_ach_transfers", "users", "Saved user ACH payout methods (account/routing numbers encrypted and excluded)"),
      entry("user_payout_method_checks", "users", "Saved user physical check payout addresses"),
      entry("user_payout_method_paypal_transfers", "users", "Saved user PayPal payout methods"),
      entry("user_payout_method_wires", "users", "Saved user wire payout methods (account/BIC encrypted and excluded)"),
      entry("user_payout_method_wise_transfers", "users", "Saved user Wise payout methods (recipient details encrypted and excluded)"),
      entry("comments", "users", "Comments on records (content is Lockbox-encrypted and excluded; metadata only)"),
      entry("comment_reactions", "users", "Emoji reactions on comments"),
      entry("tours", "users", "In-app onboarding tour completion records"),
      entry("tasks", "users", "Internal admin/user task records"),

      # Ledger & Banking
      entry("ledgers", "ledger", "Primary accounting ledgers belonging to organizations/entities"),
      entry("subledgers", "ledger", "Sub-accounts within a ledger (e.g. card grants)"),
      entry("ledger_items", "ledger", "Current source-of-truth ledger entries (prefer over legacy hcb_codes); amounts in integer cents"),
      entry("ledger_items_tags", "ledger", "Join table linking ledger_items to tags", pk: nil, time: nil),
      entry("ledger_mappings", "ledger", "Links ledger_items to ledgers and subledgers"),
      entry("transactions", "ledger", "Legacy transaction records (prefer ledger_items for current accounting)"),
      entry("personal_transactions", "ledger", "Personal transaction records"),
      entry("canonical_transactions", "ledger", "Normalized settled bank/card transactions", url: "/canonical_transactions/{id}"),
      entry("canonical_pending_transactions", "ledger", "Normalized pending bank/card transactions", url: "/canonical_pending_transactions/{id}"),
      entry("canonical_event_mappings", "ledger", "Legacy mappings from canonical_transactions to events (prefer ledger_mappings)"),
      entry("canonical_hashed_mappings", "ledger", "Mappings linking canonical_transactions to hashed_transactions"),
      entry("canonical_pending_event_mappings", "ledger", "Mappings from canonical_pending_transactions to events"),
      entry("canonical_pending_declined_mappings", "ledger", "Mappings for declined pending transactions"),
      entry("canonical_pending_settled_mappings", "ledger", "Mappings linking settled pending transactions to canonical_transactions"),
      entry("hashed_transactions", "ledger", "Deduplicated hashed transaction fingerprints from bank feeds"),
      entry("hcb_codes", "ledger", "Legacy transaction wrapper records (prefer ledger_items)", url: "/hcb/{id}"),
      entry("hcb_codes_tags", "ledger", "Join table linking hcb_codes to tags", pk: nil, time: nil),
      entry("hcb_code_personal_transactions", "ledger", "Join table linking hcb_codes to personal_transactions"),
      entry("hcb_code_pins", "ledger", "Pinned transactions on organizations"),
      entry("hcb_code_tag_suggestions", "ledger", "Suggested tags for hcb_codes"),
      entry("tags", "ledger", "Transaction tags defined by organizations"),
      entry("transaction_categories", "ledger", "Expense/income category definitions"),
      entry("transaction_category_mappings", "ledger", "Mappings assigning categories to transactions/ledger items"),
      entry("suggested_pairings", "ledger", "Automated pairing suggestions between transactions and transfers"),
      entry("admin_ledger_audits", "ledger", "Admin ledger reconciliation audit runs", url: "/admin/ledger_audits/{id}"),
      entry("admin_ledger_audit_tasks", "ledger", "Individual review items inside an admin_ledger_audit"),
      entry("bank_accounts", "ledger", "Connected bank accounts (plaid_access_token encrypted and excluded)"),
      entry("bank_fees", "ledger", "Bank fees assessed against organizations"),
      entry("fees", "ledger", "Fiscal sponsorship fee records"),
      entry("fee_relationships", "ledger", "Links between fee records and source transactions"),
      entry("fee_revenues", "ledger", "Fiscal sponsorship fee revenue records"),
      entry("fee_reimbursements", "ledger", "Reimbursements of fiscal sponsorship fees"),
      entry("fee_reimbursement_groups", "ledger", "Batches of fee_reimbursements"),
      entry("column_account_numbers", "ledger", "Column virtual account numbers (account/routing/BIC encrypted and excluded)"),
      entry("column_statements", "ledger", "Monthly Column bank statements"),
      entry("increase_account_numbers", "ledger", "Increase virtual account numbers (account/routing encrypted and excluded)"),

      # Transfers & Payments
      entry("ach_transfers", "transfers", "Outgoing ACH transfers (amounts in cents; account/routing encrypted and excluded)", url: "/ach_transfers/{id}"),
      entry("checks", "transfers", "Outgoing physical checks via Lob (description encrypted and excluded)", url: "/checks/{id}"),
      entry("increase_checks", "transfers", "Outgoing physical checks issued via Increase", url: "/admin/{id}/increase_check_process"),
      entry("check_deposits", "transfers", "Incoming deposited checks", url: "/admin/check_deposits/{id}"),
      entry("disbursements", "transfers", "Org-to-org internal transfers/disbursements", url: "/disbursements/{id}"),
      entry("wires", "transfers", "Outgoing domestic/international wire transfers (account/BIC encrypted and excluded)", url: "/wires/{id}"),
      entry("wise_transfers", "transfers", "Outgoing Wise transfers (recipient details encrypted and excluded)", url: "/wise_transfers/{id}"),
      entry("paypal_transfers", "transfers", "Outgoing PayPal payouts", url: "/admin/{id}/paypal_transfer_process"),
      entry("payments", "transfers", "Unified outgoing payment requests", url: "/payments/{id}"),
      entry("payment_attempts", "transfers", "Individual fulfillment attempts for payments"),
      entry("payment_recipients", "transfers", "Saved payment recipients (information JSON encrypted and excluded)"),
      entry("payees", "transfers", "Organization payee records"),
      entry("repayments", "transfers", "Repayments of personal/erroneous expenses back to organizations"),
      entry("lob_addresses", "transfers", "Validated mailing addresses used for Lob checks"),

      # Cards & Card Grants
      entry("stripe_cards", "cards", "Stripe Issuing cards (virtual and physical)", url: "/stripe_cards/{id}"),
      entry("stripe_cardholders", "cards", "Stripe Issuing cardholder profiles linked to users"),
      entry("stripe_authorizations", "cards", "Stripe Issuing card authorization events"),
      entry("stripe_card_personalization_designs", "cards", "Custom physical card artwork designs"),
      entry("stripe_service_fees", "cards", "Stripe processing/issuing service fees"),
      entry("stripe_topups", "cards", "Stripe Issuing balance top-ups"),
      entry("card_charges", "cards", "Settled Stripe card charges"),
      entry("card_charge_raw_stripe_transactions", "cards", "Join table linking card_charges to raw_stripe_transactions"),
      entry("card_grants", "cards", "HCB Card Grants issued to recipients"),
      entry("card_grant_settings", "cards", "Default card grant policies per organization"),
      entry("card_grant_pre_authorizations", "cards", "Pre-authorization requests on card grants"),
      entry("emburse_cards", "cards", "Legacy Emburse cards", url: "/emburse_cards/{id}"),
      entry("emburse_card_requests", "cards", "Legacy Emburse card requests"),
      entry("emburse_transactions", "cards", "Legacy Emburse card transactions"),
      entry("emburse_transfers", "cards", "Legacy Emburse balance transfers"),

      # Donations & Invoices
      entry("donations", "donations_and_invoices", "Incoming donations (amounts in cents; stripe_client_secret excluded)", url: "/donations/{id}"),
      entry("donation_goals", "donations_and_invoices", "Fundraising goals configured on organization donation pages"),
      entry("donation_payouts", "donations_and_invoices", "Stripe payouts bundling incoming donations"),
      entry("donation_tiers", "donations_and_invoices", "Preset donation amount tiers"),
      entry("recurring_donations", "donations_and_invoices", "Recurring Stripe donation subscriptions (stripe_client_secret excluded)"),
      entry("invoices", "donations_and_invoices", "Outgoing sponsor invoices", url: "/invoices/{id}"),
      entry("invoice_payouts", "donations_and_invoices", "Payouts settling paid invoices"),
      entry("sponsors", "donations_and_invoices", "Sponsor contacts/organizations billed via invoices", url: "/sponsors/{id}"),
      entry("raffles", "donations_and_invoices", "Promotional raffle entries"),

      # Reimbursements & Receipts
      entry("reimbursement_reports", "reimbursements_and_receipts", "Expense reimbursement reports submitted by users", url: "/reimbursement/reports/{id}"),
      entry("reimbursement_expenses", "reimbursements_and_receipts", "Line-item expenses inside a reimbursement_report"),
      entry("reimbursement_expense_payouts", "reimbursements_and_receipts", "Links between reimbursement_expenses and payout transfers"),
      entry("reimbursement_payout_holdings", "reimbursements_and_receipts", "Held reimbursement payouts awaiting review or release"),
      entry("receipts", "reimbursements_and_receipts", "Uploaded receipt records (OCR textual_content encrypted and excluded)"),
      entry("lost_receipt_items", "reimbursements_and_receipts", "Transactions marked as having lost receipts"),
      entry("lost_receipt_statements", "reimbursements_and_receipts", "Signed lost-receipt declaration statements"),

      # Tax & Payroll
      entry("employees", "tax_and_payroll", "Payroll employee records", url: "/employees/{id}"),
      entry("employee_payments", "tax_and_payroll", "Payments made to payroll employees"),
      entry("payroll_positions", "tax_and_payroll", "Payroll positions linking employees to organizations"),
      entry("payroll_invoices", "tax_and_payroll", "Invoices funding payroll runs"),
      entry("tax_forms", "tax_and_payroll", "1099/W-9 tax form filing records (signing_url encrypted and excluded)"),
      entry("w9s", "tax_and_payroll", "Uploaded W-9 metadata (document url excluded)"),

      # Raw Banking Feeds
      entry("raw_column_transactions", "raw_banking", "Raw settled transactions imported from Column"),
      entry("raw_csv_transactions", "raw_banking", "Raw transactions imported from manual CSV uploads"),
      entry("raw_emburse_transactions", "raw_banking", "Raw transactions imported from Emburse"),
      entry("raw_increase_transactions", "raw_banking", "Raw settled transactions imported from Increase"),
      entry("raw_intrafi_transactions", "raw_banking", "Raw transactions imported from IntraFi"),
      entry("raw_plaid_transactions", "raw_banking", "Raw transactions imported from Plaid"),
      entry("raw_stripe_transactions", "raw_banking", "Raw settled transactions imported from Stripe"),
      entry("raw_pending_bank_fee_transactions", "raw_banking", "Raw pending bank fee transactions"),
      entry("raw_pending_column_transactions", "raw_banking", "Raw pending transactions from Column"),
      entry("raw_pending_donation_transactions", "raw_banking", "Raw pending donation transactions"),
      entry("raw_pending_fee_revenue_transactions", "raw_banking", "Raw pending fee revenue transactions"),
      entry("raw_pending_incoming_disbursement_transactions", "raw_banking", "Raw pending incoming disbursement transactions"),
      entry("raw_pending_invoice_transactions", "raw_banking", "Raw pending invoice transactions"),
      entry("raw_pending_outgoing_ach_transactions", "raw_banking", "Raw pending outgoing ACH transactions"),
      entry("raw_pending_outgoing_check_transactions", "raw_banking", "Raw pending outgoing check transactions"),
      entry("raw_pending_outgoing_disbursement_transactions", "raw_banking", "Raw pending outgoing disbursement transactions"),
      entry("raw_pending_stripe_service_fee_transactions", "raw_banking", "Raw pending Stripe service fee transactions"),
      entry("raw_pending_stripe_transactions", "raw_banking", "Raw pending transactions from Stripe"),

      # Operations & Governance
      entry("activities", "operations", "PublicActivity audit feed entries across HCB"),
      entry("ahoy_events", "operations", "Ahoy analytics event records"),
      entry("ahoy_messages", "operations", "Sent email delivery metadata (encrypted content excluded)"),
      entry("ahoy_visits", "operations", "Ahoy analytics visit records (visit/visitor tokens excluded)"),
      entry("discord_messages", "operations", "Discord notification log records"),
      entry("exports", "operations", "Generated data export jobs"),
      entry("flipper_features", "operations", "Flipper feature flag definitions", pk: "id"),
      entry("flipper_gates", "operations", "Flipper feature flag gate assignments", pk: "id"),
      entry("governance_admin_transfer_limits", "operations", "Per-admin daily transfer approval dollar limits"),
      entry("governance_admin_transfer_approval_attempts", "operations", "Audit log of admin transfer approval limit checks"),
      entry("governance_request_contexts", "operations", "HTTP/session provenance attached to governance actions"),
      entry("maintenance_tasks_runs", "operations", "MaintenanceTasks job execution history"),
      entry("marketing_inquiries", "operations", "Inbound marketing/sponsorship inquiries"),
      entry("metrics", "operations", "Precomputed platform metrics snapshots"),
      entry("nondisposable_disposable_domains", "operations", "Blocklist of disposable email domains"),
      entry("outgoing_twilio_messages", "operations", "Outbound SMS delivery logs"),
      entry("twilio_messages", "operations", "Inbound SMS logs (e.g. receipt uploads)")
    ].freeze

    TABLES_BY_NAME = TABLES.index_by(&:name).freeze
    DOMAINS = TABLES.map(&:domain).uniq.freeze

    class << self
      def allowed_table?(name)
        table = name.to_s.downcase
        !FORBIDDEN_TABLES.include?(table) && TABLES_BY_NAME.key?(table)
      end

      def forbidden_table?(name)
        FORBIDDEN_TABLES.include?(name.to_s.downcase)
      end

      def fetch(name)
        TABLES_BY_NAME[name.to_s.downcase]
      end

      def tables(domain: nil, search: nil)
        list = TABLES
        if domain.present?
          d = domain.to_s.downcase
          list = list.select { |t| t.domain == d }
        end
        if search.present?
          q = search.to_s.downcase
          list = list.select { |t| t.name.include?(q) || t.description.downcase.include?(q) }
        end
        list
      end

      def excluded_column?(table_name, column_name)
        table = table_name.to_s.downcase
        col = column_name.to_s.downcase

        return true if col.end_with?("_ciphertext", "_bidx")
        return true if FORBIDDEN_COLUMNS.fetch(table, EMPTY_SET).include?(col)
        return true if secret_policy_columns.fetch(table, EMPTY_SET).include?(col)

        false
      end

      def allowed_columns(table_name, raw_columns)
        raw_columns.reject { |col| excluded_column?(table_name, col) }
      end

      def sensitive_sample_column?(column_name)
        SENSITIVE_SAMPLE_COLUMN.match?(column_name.to_s)
      end

      def suggest_tables(unknown_name, limit: 5)
        checker = DidYouMean::SpellChecker.new(dictionary: TABLES_BY_NAME.keys)
        checker.correct(unknown_name.to_s.downcase).first(limit)
      end

      def suggest_columns(unknown_name, available_columns, limit: 5)
        checker = DidYouMean::SpellChecker.new(dictionary: available_columns)
        checker.correct(unknown_name.to_s.downcase).first(limit)
      end

      # Maps table_name => Set<column_name> for every `secret :field` declared on
      # any ApplicationPolicy subclass, keeping SQL exclusions synchronized with Authz.
      def secret_policy_columns
        @secret_policy_columns ||= build_secret_policy_columns
      end

      def reset_caches!
        @secret_policy_columns = nil
      end

      private

      def build_secret_policy_columns
        Rails.application.eager_load! unless Rails.application.config.eager_load

        result = Hash.new { |h, k| h[k] = Set.new }
        ApplicationPolicy.descendants.each do |policy|
          next unless policy.name&.safe_constantize == policy

          secrets = policy.field_rules.select { |_field, rule| rule == :secret }.keys
          next if secrets.empty?

          model = begin
            policy.record_class
          rescue NameError
            next
          end
          next unless model.is_a?(Class) && model < ApplicationRecord && !model.abstract_class?

          table = model.table_name
          secrets.each do |field|
            name = field.to_s
            result[table] << name
            result[table] << "#{name}_ciphertext"
            result[table] << "#{name}_bidx"
          end
        end
        result.transform_values(&:freeze).freeze
      end

    end

  end
end
