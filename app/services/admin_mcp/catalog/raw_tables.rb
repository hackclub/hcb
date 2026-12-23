# frozen_string_literal: true

module AdminMcp
  class Catalog
    # HCB's own tables, for staff asking something the friendlier tables don't
    # cover (R1, R4): engineering's data health questions, mostly.
    #
    # Only tables listed here are included, so a new table stays out until
    # someone adds it. Columns are sorted by name: credentials are dropped,
    # personal details are hidden, and JSON is hidden too, since nobody has
    # checked what's inside.
    module RawTables
      # table => [model, what it is, link to its page]. The link is a path in SQL;
      # `t` is the row. Without one, it links to its organization.
      TABLES = {
        "canonical_transactions"                         => ["CanonicalTransaction", "Settled bank transactions, before HCB groups them into `transactions`", "'/canonical_transactions/' || t.id"],
        "canonical_pending_transactions"                 => ["CanonicalPendingTransaction", "Pending transactions HCB expects to settle", "'/canonical_pending_transactions/' || t.id"],
        "canonical_event_mappings"                       => ["CanonicalEventMapping", "Which organization each settled transaction belongs to", nil],
        "canonical_pending_event_mappings"               => ["CanonicalPendingEventMapping", "Which organization each pending transaction belongs to", nil],
        "canonical_pending_settled_mappings"             => ["CanonicalPendingSettledMapping", "Which pending transaction became which settled one", "'/admin/pending_ledger'"],
        "canonical_pending_declined_mappings"            => ["CanonicalPendingDeclinedMapping", "Pending transactions that were declined", "'/admin/pending_ledger'"],
        "hcb_codes"                                      => ["HcbCode", "The older way of grouping transactions", "'/admin/hcb_codes'"],
        "ledgers"                                        => ["Ledger", "One ledger per organization, card grant or legal entity", "'/admin/ledger_items'"],
        "ledger_mappings"                                => ["Ledger::Mapping", "Which ledger each transaction is on, and who put it there", "'/admin/ledger_items/' || t.ledger_item_id"],
        "card_charges"                                   => ["CardCharge", "Card purchases", "'/stripe_cards/' || t.stripe_card_id"],
        "stripe_authorizations"                          => ["StripeAuthorization", "Older card authorizations", "'/stripe_cards/' || t.stripe_card_id"],
        "raw_plaid_transactions"                         => ["RawPlaidTransaction", "What the bank sent, through Plaid", "'/admin/raw_transactions'"],
        "raw_column_transactions"                        => ["RawColumnTransaction", "What Column sent", "'/admin/raw_transactions'"],
        "raw_increase_transactions"                      => ["RawIncreaseTransaction", "What Increase sent", "'/admin/raw_transactions'"],
        "raw_stripe_transactions"                        => ["RawStripeTransaction", "What Stripe sent", "'/admin/raw_transactions'"],
        "raw_csv_transactions"                           => ["RawCsvTransaction", "Transactions staff typed in", "'/admin/raw_transactions'"],
        "raw_intrafi_transactions"                       => ["RawIntrafiTransaction", "IntraFi sweeps", "'/admin/raw_intrafi_transactions'"],
        "transaction_categories"                         => ["TransactionCategory", "Categories a transaction can have", "'/admin/ledger'"],
        "fees"                                           => ["Fee", "The HCB fee owed on each piece of income", nil],
        "bank_fees"                                      => ["BankFee", "HCB fees charged to organizations", nil],
        "fee_revenues"                                   => ["FeeRevenue", "Weekly fee income for HCB", "'/admin/fee_revenues'"],
        "stripe_service_fees"                            => ["StripeServiceFee", "What Stripe charged HCB", "'/admin/ledger'"],
        "recurring_donations"                            => ["RecurringDonation", "Monthly donations", "'/admin/recurring_donations'"],
        "donation_goals"                                 => ["Donation::Goal", "Fundraising goals", nil],
        "donation_tiers"                                 => ["Donation::Tier", "Donation tiers", nil],
        "invoice_payouts"                                => ["InvoicePayout", "Stripe payouts for invoices", "'/admin/invoices'"],
        "donation_payouts"                               => ["DonationPayout", "Stripe payouts for donations", "'/admin/donations'"],
        "lob_checks"                                     => ["Check", "Checks mailed before 2023", "'/admin/checks'"],
        "event_plans"                                    => ["Event::Plan", "Which plan each organization is on, and was on", nil],
        "event_configurations"                           => ["Event::Configuration", "Organization settings", nil],
        "event_follows"                                  => ["Event::Follow", "Who follows which organization", nil],
        "event_reimbursement_reviewer_opt_ins"           => ["Event::ReimbursementReviewer::OptIn", "Who reviews reimbursements", nil],
        "organizer_position_deletion_requests"           => ["OrganizerPositionDeletionRequest", "Requests to leave a team", "'/organizer_position_deletion_requests/' || t.id"],
        "organizer_position_spending_controls"           => ["OrganizerPosition::Spending::Control", "Spending limits on members", "'/admin/events'"],
        "organizer_position_spending_control_allowances" => ["OrganizerPosition::Spending::Control::Allowance", "Allowances given to members", "'/admin/events'"],
        "card_grant_settings"                            => ["CardGrantSetting", "Each organization's defaults for card grants", nil],
        "card_grant_pre_authorizations"                  => ["CardGrant::PreAuthorization", "Purchases checked before a card grant could be used", "'/grants/' || t.card_grant_id"],
        "payees"                                         => ["Payee", "People and companies organizations pay", nil],
        "payments"                                       => ["Payment", "Payments to payees", "'/payments/' || t.id"],
        "payment_attempts"                               => ["Payment::Attempt", "Each try at sending a payment", "'/payments/' || t.payment_id"],
        "payroll_positions"                              => ["Payroll::Position", "Contractors", "'/payroll_positions/' || t.id"],
        "payroll_invoices"                               => ["Payroll::Invoice", "What contractors billed", "'/payroll_invoices/' || t.id"],
        "legal_entities"                                 => ["LegalEntity", "People and companies, for tax", "'/admin/legal_entities'"],
        "tax_forms"                                      => ["Tax::Form", "W-9s and W-8s", "'/admin/tax_forms'"],
        "employees"                                      => ["Employee", "Employees on payroll", "'/admin/employees'"],
        "employee_payments"                              => ["Employee::Payment", "Payroll payments", "'/admin/employee_payments'"],
        "g_suites"                                       => ["GSuite", "Google Workspace domains", "'/g_suites/' || t.id"],
        "g_suite_accounts"                               => ["GSuiteAccount", "Google Workspace accounts", "'/g_suites/' || t.g_suite_id"],
        "g_suite_revocations"                            => ["GSuite::Revocation", "Google Workspaces being shut down", "'/g_suites/' || t.g_suite_id"],
        "reimbursement_expense_payouts"                  => ["Reimbursement::ExpensePayout", "Money moved to pay reimbursements", nil],
        "reimbursement_payout_holdings"                  => ["Reimbursement::PayoutHolding", "Reimbursements on their way out", "'/admin/reimbursements'"],
        "repayments"                                     => ["Repayment", "Transfers that paid an expense back", "'/disbursements/' || t.disbursement_id"],
        "lost_receipt_statements"                        => ["LostReceipt::Statement", "Signed statements for lost receipts", "'/admin/receipts'"],
        "lost_receipt_items"                             => ["LostReceipt::Item", "What was bought, on those statements", "'/admin/receipts'"],
        "suggested_pairings"                             => ["SuggestedPairing", "Receipts HCB matched to transactions", "'/admin/receipts'"],
        "admin_ledger_audits"                            => ["Admin::LedgerAudit", "Weekly ledger audits", "'/admin/ledger_audits/' || t.id"],
        "admin_ledger_audit_tasks"                       => ["Admin::LedgerAudit::Task", "Transactions picked for an audit", "'/admin/ledger_audits/' || t.admin_ledger_audit_id"],
        "governance_admin_transfer_limits"               => ["Governance::Admin::Transfer::Limit", "How much each admin may approve", "'/users/' || t.user_id || '/admin'"],
        "governance_admin_transfer_approval_attempts"    => ["Governance::Admin::Transfer::ApprovalAttempt", "Each time an admin tried to approve a transfer", "'/users/' || t.user_id || '/admin'"],
        "referral_programs"                              => ["Referral::Program", "Referral programs", "'/admin/referral_programs'"],
        "referral_links"                                 => ["Referral::Link", "Links in referral programs", "'/admin/referral_programs'"],
        "referral_attributions"                          => ["Referral::Attribution", "Who came from which referral", "'/admin/referral_programs'"],
        "documents"                                      => ["Document", "Files on organizations", "'/documents/' || t.id"],
        "column_statements"                              => ["Column::Statement", "Bank statements from Column", "'/admin/column_statements'"],
        "column_account_numbers"                         => ["Column::AccountNumber", "Organizations' own account numbers", "'/admin/account_numbers'"],
        "emburse_cards"                                  => ["EmburseCard", "Cards from before Stripe", "'/emburse_cards/' || t.id"],
        "emburse_transactions"                           => ["EmburseTransaction", "Purchases on those cards", "'/emburse_transactions/' || t.id"],
        "emburse_transfers"                              => ["EmburseTransfer", "Money put on those cards", nil],
        "contract_parties"                               => ["Contract::Party", "Who has to sign each contract, and whether they have", "'/admin/contracts'"],
        "organizer_position_invite_requests"             => ["OrganizerPositionInvite::Request", "People asking to join a team through an invite link", "'/admin/events'"],
        "event_scoped_tags"                              => ["Event::ScopedTag", "Tags an organization puts on the ones under it", "'/admin/events'"],
        "payment_recipients"                             => ["PaymentRecipient", "People organizations have paid before", nil],
        "personal_transactions"                          => ["PersonalTransaction", "Purchases reported as personal, to be paid back", "'/admin/ledger_items/' || t.ledger_item_id"],
        "repayment_splits"                               => ["Repayment::Split", "Repayments that covered several expenses", "'/disbursements/' || t.original_disbursement_id"],
        "transaction_category_mappings"                  => ["TransactionCategoryMapping", "Which category each transaction has, and how it was chosen", "'/admin/ledger'"],
        "stripe_topups"                                  => ["StripeTopup", "Money HCB added to its Stripe balance", "'/admin/ledger'"],
        "exports"                                        => ["Export", "Files people exported", "'/admin/users'"],
        "raffles"                                        => ["Raffle", "Raffle entries", "'/admin/users'"],
      }.freeze

      CREDENTIAL = /token|secret|password|passwd|_hash\z|\Ahash|bidx\z|signing_url|dkim|verification_key|private|webauthn|hosted_|_pdf\z/
      PERSONAL = /account_number|routing|bic_code|iban|swift|ssn|\btin\b|tax_id|birthday|date_of_birth|address(?!_check)|phone|(?:\A|_)tel\z|\Azip|postal|latitude|longitude|\Aip\z|ip_address|lob_url|unique_bank|recipient_information|(?:\A|_)url\z/
      # Fine despite their names.
      NOT_PERSONAL = /_verified\z|_id\z|_at\z/

      module_function

      def add_to(all)
        connection = ActiveRecord::Base.connection

        TABLES.each do |name, (model_name, about, link)|
          model = model_name.constantize
          next unless connection.table_exists?(model.table_name)

          all[name] = build(name, model, "#{about}.", link)
        end
        all
      end

      def build(name, model, about, link)
        Table.new(name, about, group: "HCB's own tables (staff only)").tap do |t|
          t.from "public.#{model.table_name} t"
          t.where "t.deleted_at IS NULL" if model.column_names.include?("deleted_at")

          model.columns.each { |column| add_column(t, model, column) }

          t.column :url, link_sql(model, link) unless t.column_named("url")
        end
      end

      def add_column(t, model, column)
        name = column.name
        ref = "t.#{ActiveRecord::Base.connection.quote_column_name(name)}"
        attribute = name.delete_suffix("_ciphertext")

        case classify(model, name, column.type)
        when :credential then t.withhold(attribute) unless name.end_with?("_bidx")
        when :hidden then t.sensitive(attribute, model, present: "#{ref} IS NOT NULL")
        when :user_written then t.user_written(name, column.type == :citext ? "#{ref}::text" : ref)
        else t.column(name, ref)
        end
      end

      def classify(model, name, type)
        attribute = name.delete_suffix("_ciphertext")
        rule = declared_rules(model)[attribute.to_sym]

        return :credential if rule == :secret || name.match?(CREDENTIAL)
        return :hidden if name.end_with?("_ciphertext") || (rule && rule != :public)
        return :hidden if type.in?(%i[json jsonb])
        return :hidden if name.match?(PERSONAL) && !name.match?(NOT_PERSONAL)
        return :user_written if type.in?(%i[text citext]) || (type == :string && name.match?(/name|memo|description|note|reason|label|title|purpose|message|merchant/))

        :plain
      end

      # What the model's policy says about its fields (ApplicationPolicy.field_rules).
      def declared_rules(model)
        policy = "#{model.name}Policy".safe_constantize
        policy.respond_to?(:field_rules) ? policy.field_rules : {}
      end

      def link_sql(model, link)
        return Tables.url(link) if link
        return Tables.org_link("t.event_id") if model.column_names.include?("event_id")

        Tables.url("'/admin/events'")
      end

    end

  end
end
