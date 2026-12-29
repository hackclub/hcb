# frozen_string_literal: true

require "sidekiq/web"
require "sidekiq/cron/web"

Rails.application.routes.draw do
  # For details on the DSL available within this file, see https://guides.rubyonrails.org/routing.html
  get "up" => "rails/health#show", as: :rails_health_check
  post Rails.configuration.constants[:csp_violation_report_path], to: "csp_violation_reports#create"
  match "#{Rails.configuration.constants[:posthog_proxy_path]}(/*path)",
        to: PosthogProxyEndpoint.new,
        via: [:get, :post, :head, :options],
        format: false
  get "/my_ip", to: "admin#my_ip"

  # Model Context Protocol server: see McpService::Server and McpOauthController.
  # These sit above the events routes, which would otherwise take /mcp as a slug.
  match "mcp", to: "mcp#handle", via: [:get, :post, :delete]
  post "mcp/receipts", to: "mcp_receipts#create", as: :mcp_receipts, format: false
  put "mcp/receipts/staged", to: "mcp_receipts#stage", as: :mcp_staged_receipt, format: false
  post "mcp/oauth/register", to: "mcp_oauth#register", as: :mcp_oauth_register
  get ".well-known/oauth-protected-resource/mcp", to: "mcp_oauth#protected_resource", as: :mcp_protected_resource_metadata
  get ".well-known/oauth-protected-resource", to: "mcp_oauth#protected_resource"
  get ".well-known/oauth-authorization-server", to: "mcp_oauth#authorization_server"

  # Admin MCP server ("Plan Mode"): see AdminMcpService::Server and AdminMcpController.
  match "mcp/admin", to: "admin_mcp#handle", via: [:get, :post, :delete], as: :admin_mcp
  post "mcp/admin/oauth/register", to: "admin_mcp_oauth#register", as: :admin_mcp_oauth_register
  get ".well-known/oauth-protected-resource/mcp/admin", to: "admin_mcp_oauth#protected_resource", as: :admin_mcp_protected_resource_metadata

  # Human-in-the-loop control plane, approval UI, and audit logs for Admin MCP (R6, R8, A4-A16).
  # Mounted outside AdminConstraint so any user who can approve an action (A3) or manage their
  # own agent connection (even while pretending not to be an admin, R8) can access it.
  namespace :admin_mcp, path: "admin/mcp" do
    root to: "dashboard#index"
    get "records/:resource/:id", to: "records#show", as: :record
    resources :connections, only: [:index, :update] do
      member do
        post :disconnect
      end
    end
    resources :requests, only: [:index, :show], param: :request_uid do
      member do
        post :approve
        post :reject
        post :undo
      end
    end
    resources :logs, only: [:index] do
      post :review, on: :member
    end
  end

  constraints AdminConstraint do
    mount Sidekiq::Web => "/sidekiq"
    mount MaintenanceTasks::Engine, at: "/maintenance_tasks"
    mount Flipper::UI.app(Flipper), at: "flipper", as: "flipper"
    mount PgHero::Engine, at: "pghero"
  end
  constraints AuditorConstraint do
    mount Audits1984::Engine => "/console"
    mount Blazer::Engine, at: "blazer"
    mount SchemaEndpoint.instance => "/schema"
  end
  get "/sidekiq", to: redirect("users/auth") # fallback if adminconstraint fails, meaning user is not signed in
  if Rails.env.development?
    mount LetterOpenerWeb::Engine, at: "/letter_opener"
  end

  concern :commentable do
    resources :comments, shallow: true, except: [:show, :index] do
      resources :reactions, only: [:update], controller: "comment/reactions", action: "react"
    end
  end

  # API documentation
  namespace :docs do
    resources :api, only: [] do
      collection do
        # This crazy nesting is to get Rails to generate meaningful route helpers
        get "v3(/*path)", to: "api#v3"
        get "/", to: redirect("/docs/api/v3")
      end
    end
  end

  # V3 API
  mount Api::V3 => "/"

  root to: "static_pages#index"
  get "stats", to: "stats#stats"
  get "stats_custom_duration", to: "stats#stats_custom_duration"
  get "stats/admin_receipt_stats", to: "stats#admin_receipt_stats"
  get "project_stats", to: "stats#project_stats"
  get "bookkeeping", to: "admin#bookkeeping"
  get "stripe_charge_lookup", to: "static_pages#stripe_charge_lookup"
  get "money-printer", to: "money_printer#index", as: :money_printer

  resources :raffles, only: [:new, :create]

  resources :receipts, only: [:create, :destroy] do
    collection do
      post "link"
      get "link_modal"
    end

    member do
      post "reverse"
      get "reimbursement_form"
    end
  end

  scope :my do
    get "/", to: redirect("/"), as: :my

    get "settings", to: "users#edit", as: :my_settings
    get "settings/address", to: "users#edit_address"
    get "settings/payouts", to: "users#edit_payout"
    get "settings/tax", to: "users#edit_tax"
    resources :payout_methods, only: [:create, :update], controller: "legal_entity/payout_methods", path: "settings/payouts/methods" do
      member do
        patch :set_default
        patch :archive
        patch :complete_details
      end
    end
    get "settings/previews", to: "users#edit_featurepreviews"
    get "settings/security", to: "users#edit_security"
    get "settings/notifications", to: "users#edit_notifications"
    get "settings/integrations", to: "users#edit_integrations"
    get "settings/admin", to: "users#edit_admin"
    get "payroll", to: "my#payroll", as: :my_payroll
    get "pay", to: "my#pay", as: :my_pay

    resources :payroll_positions, only: [] do
      resources :invoices, only: [:new, :create], controller: "payroll/invoices"
    end
    get "payroll_positions/:id", to: "payroll/positions#onboarding", as: :onboarding_payroll_position

    get "feed", to: "my#feed", as: :my_feed
    get "inbox", to: "my#inbox", as: :my_inbox
    get "activities", to: "my#activities", as: :my_activities
    post "toggle_admin_activities", to: "my#toggle_admin_activities", as: :toggle_admin_activities
    get "tasks", to: "my#tasks", as: :my_tasks
    get "reimbursements", to: "my#reimbursements", as: :my_reimbursements
    get "reimbursements/:section", to: "my#reimbursements_section", as: :my_reimbursements_section, constraints: { section: /assigned|unassigned|mine/ }
    get "reimbursements_icon", to: "my#reimbursements_icon", as: :my_reimbursements_icon

    get "receipts", to: redirect("/my/inbox")
    post "receipts/upload", to: "static_pages#receipt", as: :my_receipts_upload
    get "missing_receipts", to: "my#missing_receipts_list", as: :my_missing_receipts_list
    get "missing_receipts_icon", to: "my#missing_receipts_icon", as: :my_missing_receipts_icon
    get "receipt_bin/suggested_pairings", to: "static_pages#suggested_pairings", as: :suggested_pairings

    post "receipt_report", to: "users#receipt_report", as: :trigger_receipt_report

    get "cards", to: "my#cards", as: :my_cards
    get "cards/shipping", to: "stripe_cards#shipping", as: :my_cards_shipping
  end

  resources :mailbox_addresses, only: [:create, :show] do
    member do
      post "activate"
    end
  end

  resources :suggested_pairings, only: [] do
    member do
      post "ignore"
      post "accept"
    end
  end

  get "receiptable/:receiptable_type/:receiptable_id/lost_receipt", to: "receiptables#lost_receipt", as: :receiptable_lost_receipt
  post "receiptable/:receiptable_type/:receiptable_id/mark_no_or_lost", to: "receiptables#mark_no_or_lost", as: :receiptable_mark_no_or_lost

  # Feature-flags
  post "enable_feature", to: "features#enable_feature"
  post "disable_feature", to: "features#disable_feature"

  resources :users, only: [:show, :edit, :update], concerns: :commentable do
    collection do
      get "auth", to: "logins#new"
      get "webauthn/auth_options", to: "users#webauthn_options"
      post "toggle_pretend_is_not_admin", to: "users#toggle_pretend_is_not_admin"

      # SMS Auth
      post "start_sms_auth_verification", to: "users#start_sms_auth_verification"
      post "complete_sms_auth_verification", to: "users#complete_sms_auth_verification"

      # Logout
      delete "logout", to: "users#logout"
      delete "logout_session", to: "users#logout_session"
      delete "revoke/:id", to: "users#revoke_oauth_application", as: "revoke_oauth_application"
      post "make_oauth_authorization_eternal/:id", to: "users#make_oauth_authorization_eternal", as: "make_authorization_eternal"

      # sometimes users refresh the login code page and get 404'd
      get "exchange_login_code", to: redirect("/users/auth", status: 301)
      get "login_code", to: redirect("/users/auth", status: 301)

      # For compatibility with the previous WebAuthn login flow
      get "webauthn", to: redirect("/users/auth")
    end
    member do
      get "address", to: "users#edit_address"
      get "payouts", to: "users#edit_payout"
      get "tax", to: "users#edit_tax"
      get "previews", to: "users#edit_featurepreviews"
      get "security", to: "users#edit_security"
      get "notifications", to: "users#edit_notifications"
      get "integrations", to: "users#edit_integrations"
      get "admin", to: "users#edit_admin"
      get "audit_log", to: "users#audit_log"
      get "admin_details", to: "users#admin_details"
      get "admin_details_ach_transfers", to: "users#admin_details_ach_transfers"
      get "admin_details_check_deposits", to: "users#admin_details_check_deposits"
      get "admin_details_disbursements", to: "users#admin_details_disbursements"
      get "admin_details_emails", to: "users#admin_details_emails"
      get "admin_details_emburse_cards", to: "users#admin_details_emburse_cards"
      get "admin_details_increase_checks", to: "users#admin_details_increase_checks"
      get "admin_details_invoices", to: "users#admin_details_invoices"
      get "admin_details_lob_checks", to: "users#admin_details_lob_checks"
      get "admin_details_missing_receipts", to: "users#admin_details_missing_receipts"
      get "admin_details_payments", to: "users#admin_details_payments"
      get "admin_details_reimbursement_reports", to: "users#admin_details_reimbursement_reports"
      get "admin_details_stripe_cards", to: "users#admin_details_stripe_cards"
      get "admin_details_stripe_transactions", to: "users#admin_details_stripe_transactions"

      delete "logout_all", to: "users#logout_all"

      post "impersonate"
      post "unimpersonate"

      post "suppress_card_locking", to: "users#suppress_card_locking"
      delete "card_locking_suppression", to: "users#clear_card_locking_suppression"

      post "reset_billing_address", to: "users#reset_billing_address"
      post "update_admin_transfer_limit", to: "governance/admin/transfer/limits#update"
      get "admin_transfer_limit_history", to: "governance/admin/transfer/limits#history"
    end
    post "delete_profile_picture", to: "users#delete_profile_picture"
    post "generate_totp"
    post "enable_totp"
    post "disable_totp"
    post "generate_backup_codes"
    post "activate_backup_codes"
    post "disable_backup_codes"

    resources :webauthn_credentials, only: [:create, :destroy] do
      collection do
        get "register_options"
      end
    end
  end
  scope module: :users do
    resources "wrapped", only: :index do
      collection do
        get "data"
      end
    end

    resources "first", only: [:index, :create] do
      collection do
        get "welcome", to: "first#new"
        get "team", to: "first#team"
        post "verify_email", to: "first#verify_email"
        post "request_org_invite", to: "first#request_org_invite"
        delete "sign_out", to: "first#sign_out"
      end
    end


    resources :email_updates, only: [] do
      collection do
        get "verify"
        get "authorize", to: "email_updates#authorize_change"
      end
    end
  end

  resources :logins, only: [:new, :create] do
    collection do
      get "login_preference", to: "logins#choose_login_preference", as: :choose_login_preference
      post "complete" # for webauthn
      post "reauthenticate"
      get "passkey_options"
      post "passkey"
    end
    member do
      get "/", to: "logins#choose_login_preference", as: :choose_login_preference
      post "login_preference", to: "logins#set_login_preference", as: :set_login_preference

      # Request a login code
      post "email"
      post "sms"

      # TOTP
      get "totp"
      post "totp"

      get "security_key"
      post "security_key"

      get "backup_code"
      post "backup_code"

      post "complete"
    end
  end

  resources :admin, only: [:index] do
    collection do
      # The homepage links here rather than to /admin: /admin used to 301 to
      # /admin/events, and browsers cache that redirect indefinitely.
      get "home", to: "admin#index"
      get "nav", to: "admin#nav"
      get "pinned_cards", to: "admin#pinned_cards"
      get "bank_accounts", to: "admin#bank_accounts"
      get "hcb_codes", to: "admin#hcb_codes"
      get "bank_fees", to: "admin#bank_fees"
      get "fee_revenues", to: "admin#fee_revenues"
      get "users", to: "admin#users"
      get "raw_transactions", to: "admin#raw_transactions"
      get "raw_transaction_new", to: "admin#raw_transaction_new"
      post "raw_transaction_create", to: "admin#raw_transaction_create"
      get "raw_intrafi_transactions", to: "admin#raw_intrafi_transactions"
      post "raw_intrafi_transactions_import", to: "admin#raw_intrafi_transactions_import"
      get "ledger", to: "admin#ledger"
      get "ledger_items", to: "admin#ledger_items"
      get "ledger_items/:id", to: "admin#ledger_item", as: :ledger_item
      get "event_search", to: "admin#event_search"
      get "user_search", to: "admin#user_search"
      get "stripe_cards", to: "admin#stripe_cards"
      get "pending_ledger", to: "admin#pending_ledger"
      get "ach", to: "admin#ach"
      get "reimbursements", to: "admin#reimbursements"
      get "stripe_card_personalization_designs", to: "admin#stripe_card_personalization_designs"
      get "stripe_card_personalization_design_new", to: "admin#stripe_card_personalization_design_new"
      post "stripe_card_personalization_design_create", to: "admin#stripe_card_personalization_design_create"
      get "checks", to: "admin#checks"
      get "increase_checks", to: "admin#increase_checks"
      get "applications", to: "admin#applications"
      get "paypal_transfers", to: "admin#paypal_transfers"
      get "wires", to: "admin#wires"
      get "wire_lookup", to: "admin#wire_lookup"
      get "wise_transfers", to: "admin#wise_transfers"
      get "events", to: "admin#events"
      get "event_new", to: "admin#event_new"
      get "event_new_from_airtable", to: "admin#event_new_from_airtable"
      post "event_create", to: "admin#event_create"
      post "event_create_from_airtable", to: "admin#event_create_from_airtable"
      get "donations", to: "admin#donations"
      get "recurring_donations", to: "admin#recurring_donations"
      get "disbursements", to: "admin#disbursements"
      get "disbursement_new", to: "admin#disbursement_new"
      get "invoices", to: "admin#invoices"
      get "sponsors", to: "admin#sponsors"
      get "google_workspaces", to: "admin#google_workspaces"
      post "google_workspaces_verify_all", to: "admin#google_workspaces_verify_all"
      get "balances", to: "admin#balances"
      get "hq_receipts", to: "admin#hq_receipts"
      get "receipts", to: "admin#receipts"
      get "account_numbers", to: "admin#account_numbers"
      get "employees", to: "admin#employees"
      get "employee_payments", to: "admin#employee_payments"
      get "emails", to: "admin#emails"
      get "email", to: "admin#email"
      get "email_html", to: "admin#email_html"
      get "merchant_memo_check", to: "admin#merchant_memo_check"
      get "referral_programs", to: "admin#referral_programs"
      post "referral_program_create", to: "referral/programs#create"
      post "referral_link_create", to: "referral/links#create"
      get "unknown_merchants", to: "admin#unknown_merchants"
      post "request_balance_export", to: "admin#request_balance_export"
      post "request_canonical_transaction_balance_export", to: "admin#request_canonical_transaction_balance_export"
      get "active_teenagers_leaderboard", to: "admin#active_teenagers_leaderboard"
      get "new_teenagers_leaderboard", to: "admin#new_teenagers_leaderboard"
      get "contracts", to: "admin#contracts"
    end

    member do
      get "transaction", to: "admin#transaction"
      get "event_balance", to: "admin#event_balance"
      get "event_raised", to: "admin#event_raised"
      get "event_process", to: "admin#event_process"
      put "event_toggle_approved", to: "admin#event_toggle_approved"
      put "event_reject", to: "admin#event_reject"
      get "ach_start_approval", to: "admin#ach_start_approval"
      post "ach_approve", to: "admin#ach_approve"
      post "ach_send_realtime", to: "admin#ach_send_realtime"
      post "ach_reject", to: "admin#ach_reject"
      get "disbursement_process", to: "admin#disbursement_process"
      post "disbursement_approve", to: "admin#disbursement_approve"
      post "disbursement_reject", to: "admin#disbursement_reject"
      get "increase_check_process", to: "admin#increase_check_process"
      get "paypal_transfer_process", to: "admin#paypal_transfer_process"
      get "wire_process", to: "admin#wire_process"
      get "wise_transfer_process", to: "admin#wise_transfer_process"
      get "google_workspace_process", to: "admin#google_workspace_process"
      post "google_workspace_approve", to: "admin#google_workspace_approve"
      post "google_workspace_verify", to: "admin#google_workspace_verify"
      post "google_workspace_update", to: "admin#google_workspace_update"
      post "google_workspace_toggle_revocation_immunity", to: "admin#google_workspace_toggle_revocation_immunity"
      get "invoice_process", to: "admin#invoice_process"
      post "invoice_mark_paid", to: "admin#invoice_mark_paid"
    end
  end

  namespace :admin do
    namespace :ledger_audits do
      resources :tasks, only: [:index, :show, :create] do
        post :reviewed
        post :flagged
      end
    end
    resources :ledger_audits, only: [:index, :show]
    resources :w9s, only: [:index, :new, :create]
    resources :check_deposits, only: [:index, :show] do
      post "submit", on: :member
      post "reject", on: :member
    end
    resources :payments, only: [:index]
    resources :payroll_positions, only: [:index] do
      post "reject", on: :member
    end
    resources :legal_entities, only: [:index] do
      member do
        post "link_tax_legal_entity"
        post "relink"
        post "move_payment"
      end
    end
    resources :tax_forms, only: [:index]
    resources :tax1099_imports, only: [:new, :create] do
      get :legal_entities, on: :collection
    end
    resources :column_statements, only: :index do
      get "bank_account_summary_report"
    end
    resources(:event_groups, only: [:index, :create, :destroy]) do
      collection do
        get("events/:event_id", as: :event, to: "event_groups#event")
        patch("events/:event_id", to: "event_groups#update_event")
      end
      member do
        get(:statement_of_activity)
      end
      resources(:event_group_memberships, path: "memberships", only: [:destroy])
    end
  end

  post "set_event", to: "admin#set_event_multiple_transactions", as: :set_event_multiple_transactions
  post "set_event/:id", to: "admin#set_event", as: :set_event
  post "set_wise_transfer/:id", to: "admin#set_wise_transfer", as: :set_wise_transfer

  resources :organizer_position_invites, only: [:show], path: "invites" do
    post "accept"
    post "reject"
    post "cancel"
    post "resend"
    member do
      post "change_position_role"
      post "send_contract"
    end
  end

  resources :contracts, only: [] do
    member do
      post "void"
      post "reissue"
    end
  end

  namespace :contract, path: "contracts" do
    resources :parties, only: [:show] do
      member do
        post "resend"
        get "completed"
      end
    end
  end

  resources :organizer_positions, only: [:destroy], as: "organizers" do
    member do
      post "set_index"
      post "mark_visited"
      post "change_position_role"
    end

    resources :organizer_position_deletion_requests, only: [:new], as: "remove"
  end

  resources :organizer_position_deletion_requests, only: [:index, :show, :create], concerns: :commentable do
    post "close"
    post "open"
    post "assign"
    post "unassign"
  end

  resources :g_suite_accounts, only: [:index, :create, :update, :edit, :destroy], path: "g_suite_accounts" do
    put "reset_password"
    put "toggle_suspension"
    put "unmanage"
    resources :g_suite_aliases, only: [:create, :destroy], shallow: true
  end

  resources :g_suites, except: [:new, :create, :edit, :update] do
    resources :g_suite_accounts, only: [:create]
    resources :revocations, only: [:create, :destroy], controller: "g_suite/revocations"
  end

  resources :sponsors, path: "contacts"
  get "sponsors", to: redirect(path: "/contacts", status: 301)
  get "sponsors/*path", to: redirect(path: "/contacts/%{path}", status: 301), format: false
  resources :sponsors, only: [:create, :update, :destroy], as: :legacy_sponsors

  resources :invoices, only: [:show] do
    post "manually_mark_as_paid"
    post "archive"
    post "unarchive"
    post "void"
    get "hosted"
    member do
      post "refund"
    end
  end

  namespace :stripe_cards do
    resource :activation, only: [:new, :create], controller: :activation

    resources :personalization_designs, only: [:show] do
      member do
        post "make_common"
        post "make_unlisted"
      end
    end
  end
  resources :stripe_cards, only: %i[edit update create index show] do
    member do
      post "freeze"
      post "defrost"
      post "cancel"
      post "enable_cash_withdrawal"
      get "ephemeral_keys"
    end
  end

  resources :emburse_cards, only: %i[index show]

  resources :checks, only: [:show]

  resources :increase_checks, only: [] do
    member do
      post "approve"
      post "reject"
      post "stop"
    end
  end

  resources :paypal_transfers, only: [] do
    member do
      post "approve"
      post "reject"
      post "mark_failed"
    end
  end

  resources :wires, only: [:show, :edit, :update] do
    member do
      get "track"
      post "send", to: "wires#send_wire"
      post "reject"
    end
  end

  resources :wise_transfers, only: [:show, :update] do
    member do
      post "approve"
      post "reject"
      post "mark_sent"
      post "mark_failed"
    end

    collection do
      get "generate_quote"
    end
  end

  resources :ach_transfers, only: [:show] do
    member do
      post "cancel"
      post "toggle_speed"
      post "reverse"
    end
    collection do
      post "validate_routing_number"
    end
    get "confirmation", to: "ach_transfers#transfer_confirmation_letter"
  end

  resources :disbursements, only: [:new, :create, :show], concerns: :commentable do
    collection do
      get :event_search
      get :repayable_transactions
    end
    post "mark_fulfilled"
    post "reject"
    post "cancel"
    post "set_transaction_categories"
    get "confirmation", to: "disbursements#transfer_confirmation_letter"
  end

  get "disbursements", to: redirect("/admin/disbursements")

  resources :documents, except: [:index] do
    collection do
      get "", to: "documents#common_index", as: :common
    end
    get "download"
    post "toggle", to: "documents#toggle_archive"
  end

  resources :bank_accounts, only: [:new, :create, :update, :show, :index] do
    get "reauthenticate"
  end

  resources :hcb_codes, path: "/hcb", only: [:show, :edit, :update], concerns: :commentable do
    member do
      get "attach_receipt"
      get "dispute"
      post "send_receipt_sms", to: "hcb_codes#send_receipt_sms", as: :send_sms_receipt
    end

    collection do
      get "receipt_status"
    end
  end

  resources :canonical_pending_transactions, only: [:show, :update] do
    member do
      post "set_category"
    end
  end

  resources :canonical_transactions, only: [:show] do
    member do
      post "waive_fee"
      post "unwaive_fee"
      post "set_category"
    end
  end

  resources :exports, only: [] do
    collection do
      get "collect_email", to: "exports#collect_email", as: "collect_email"
      get ":event", to: "exports#transactions", as: "transactions"
      get "reimbursements/:event", to: "exports#reimbursements", as: "reimbursements"
    end
  end

  resources :transactions, only: [:index, :show, :edit, :update], path: "deprecated/transactions"

  namespace :reimbursement do
    resources :reports, only: [:show, :create, :edit, :update, :destroy] do
      post "request_reimbursement"
      post "convert_to_wise_transfer"
      post "admin_approve"
      post "admin_send_wise_transfer"
      post "retry"
      post "reverse"
      post "approve"
      post "request_changes"
      post "reject"
      post "submit"
      post "update_currency"
      post "update_payout_method"
      post "draft"
      get "wise_transfer_quote"
      get "wise_transfer_breakdown"
      get "payout_methods"
      collection do
        post "quick_expense"
        get "/:event_name/finished", to: "reports#finished", as: "finished"
      end
    end

    get "start/:event_name", to: "reports#start", as: "start_reimbursement_report"

    resources :expenses, only: [:create, :edit, :update, :destroy] do
      post "approve"
      post "unapprove"
    end
  end
  resources :reimbursement_reports, only: [], path: "reimbursements/reports", concerns: :commentable

  resources :ledgers, only: [:show]
  scope module: :ledger, as: :ledger do
    resources :items, path: "transactions", only: [:show] do
      get "hcb"
      get "dispute"
      post "pin"
      post "unpin"
      patch "rename"
      post "invoice_as_personal_transaction"
      resource :repayment, only: [:create] do
        get :candidates
      end
      get "tag_menu"
      post "toggle_tag", to: "items#toggle_tag"
    end
  end
  resources :ledger_items, only: [], path: "transactions", concerns: :commentable

  resources :employees, only: [:create, :show, :destroy] do
    post "terminate"
    post "onboard"
  end

  namespace :employee do
    resources :payments, only: [:create] do
      post "review"
      get "stub"
    end
  end

  resources :payments, only: [:show], concerns: :commentable do
    member do
      post "cancel"
      post "retry"
    end
  end

  resources :payroll_positions, only: [:show, :edit, :update], controller: "payroll/positions" do
    member do
      get "contract"
      post "terminate"
    end
  end

  resources :payroll_invoices, only: [:show], controller: "payroll/invoices", concerns: :commentable do
    member do
      post "approve"
      post "reject"
      post "cancel"
    end
  end

  get "brand_guidelines", to: redirect("branding")
  get "mobile", to: "static_pages#mobile"
  get "branding", to: "static_pages#branding"
  get "security", to: "static_pages#security"
  get "privacy", to: redirect("https://hackclub.com/privacy-and-terms/")
  get "faq", to: redirect("https://help.hcb.hackclub.com")
  get "roles", to: "static_pages#roles"
  get "admin_tools", to: "static_pages#admin_tools" # Redirects to the admin homepage with the admin redesign on.
  get "audit", to: "admin#audit"

  # Marketing landing pages. Public, server-rendered, largely static. Built so future
  # audience pages slot in under the same /for/* prefix and reuse the marketing layout.
  get "for/funders", to: "marketing#funders", as: :funders
  get "for/funders/faq", to: "marketing#funders_faq", as: :funders_faq
  post "for/funders/inquiry", to: "marketing#funder_inquiry", as: :funder_inquiry
  get "for/ai-safety", to: "marketing#ai_safety", as: :ai_safety
  get "for/ai-safety/grantmakers", to: "marketing#ai_safety_grantmakers", as: :ai_safety_grantmakers
  post "for/ai-safety/inquiry", to: "marketing#ai_safety_inquiry", as: :ai_safety_inquiry

  resources :emburse_card_requests, path: "emburse_card_requests", only: [:index, :show] do
    collection do
      get "export"
    end
  end

  resources :emburse_transactions, only: [:index, :edit, :update, :show]

  resources :donations, only: [:show, :update] do
    collection do
      get "jwks", to: "donations#jwks", defaults: { format: :json }
      get "start/:event_name", to: "donations#start_donation", as: "start_donation"
      post "start/:event_name", to: "donations#make_donation", as: "make_donation"
      get "start/:event_name/tiers/:tier_id", to: "donation/tiers#start", as: "start_donation_tier"
      get "qr/:event_name.png", to: "donations#qr_code", as: "qr_code"
      get ":event_name/:donation", to: "donations#finish_donation", as: "finish_donation"
      get ":event_name/:donation/finished", to: "donations#finished", as: "finished_donation"
      get "export"
      get "export_donors"
    end

    member do
      post "refund", to: "donations#refund"
    end
  end

  use_doorkeeper scope: "api/v4/oauth" do
    skip_controllers :authorized_applications
    controllers applications: "oauth_applications", tokens: "oauth_tokens"
  end
  use_doorkeeper_device_authorization_grant scope: "api/v4/oauth"
  post "api/v4/oauth/applications/:id/regenerate_secret", to: "oauth_applications#regenerate_secret", as: :regenerate_secret_oauth_application

  namespace :api do
    namespace :v4 do
      defaults format: :json do
        resource :user, only: [] do
          get "/", to: "users#me", as: "user"
          post :revoke
          resources :events, path: "organizations", only: [:index]
          resources :stripe_cards, path: "cards", only: [:index]
          resources :card_grants, only: [:index]
          resources :organizer_position_invites, path: "invitations", only: [:index, :show] do
            member do
              post "accept"
              post "reject"
            end
          end

          get "transactions/missing_receipt", to: "transactions#missing_receipt"
          get :available_icons
        end

        resources :users, only: [:show] do
          collection do
            get "/by_email/:email", to: "users#by_email", as: "by_email", constraints: { email: /[^\/]+/ }
          end
        end

        resources :events, path: "organizations", only: [:show] do
          resources :stripe_cards, path: "cards", only: [:index]
          get "cards/designs", to: "stripe_cards/personalization_designs#index"
          resources :card_grants, only: [:index, :create]
          resources :organizer_position_invites, path: "invitations", only: [:index, :create, :destroy]
          resources :transactions, only: [:show, :update] do
            resources :receipts, only: [:index]
            resources :comments, only: [:index, :create] # Deprecated (will be removed in the future): use shallow route

            member do
              get "memo_suggestions"
            end
          end

          resources :disbursements, path: "transfers", only: [:create]
          # TODO: shallow route these (breaking change)
          resources :donations, path: "donations", only: [:create] do
            member do
              post "payment_intent"
            end
          end

          member do
            get "sub_organizations"
            post "sub_organizations", to: "events#create_sub_organization"

            get "transactions", to: "transactions#index"
            get :followers
            get :balance_by_date
          end
        end

        resources :organizer_positions, only: [:index] do
          member do
            post "removal_request"
          end
        end

        resources :transactions, only: [:show] do
          member do
            post "mark_no_receipt"
          end
        end

        resources :donations, only: [:index, :show]

        resources :tags, only: [:index, :show, :create, :destroy]

        resources :receipts, only: [:create, :index, :destroy]

        get "cards/designs", to: "stripe_cards/personalization_designs#index"

        resources :stripe_cards, path: "cards", only: [:show, :update, :create] do
          collection do
            get "card_designs", to: "stripe_cards/personalization_designs#index" # deprecated: use cards/designs
            post "freeze"
            post "defrost"
            post "activate"
          end

          member do
            get "transactions"
            get "ephemeral_keys"
            post "cancel"
          end
        end

        resources :card_grants, only: [:show, :update] do
          member do
            post "activate"
            post "topup"
            post "withdraw"
            post "cancel"
            get "transactions"
          end
        end

        resources :invoices, only: [:index, :show, :create]
        resources :checks, only: [:index, :create, :show]
        resources :sponsors, only: [:index, :show, :create]
        resources :check_deposits, only: [:index, :show, :create]
        resources :wires, only: [:index, :show, :create]
        resources :ach_transfers, only: [:create]

        resources :comments, only: [:index, :create, :update, :destroy]

        get "stripe_terminal_connection_token", to: "stripe_terminal#connection_token"

        match "*path" => "application#not_found", via: [:get, :post]
      end
    end
  end

  get "api/current_user", to: "api#the_current_user"
  get "api/flags", to: "api#flags"

  post "twilio/webhook", to: "twilio#webhook"
  post "stripe/webhook", to: "stripe#webhook"
  post "docuseal/webhook", to: "docuseal#webhook"
  post "webhooks/column", to: "column/webhooks#webhook"
  post "taxbandits/webhook", to: "taxbandits#webhook"
  # The one-time URL handed to TaxBandits as PdfUrl. The token lives in the query
  # string so Rails' parameter filtering keeps it out of the request log.
  get "taxbandits/w9_certificate", to: "taxbandits#w9_pdf", as: :taxbandits_w9_pdf, format: true

  post "discord/event_webhook", to: "discord#event_webhook"
  post "discord/interaction_webhook", to: "discord#interaction_webhook"
  get "discord/link", to: "discord#link"
  post "discord/create_link", to: "discord#create_link"
  get "discord/setup", to: "discord#setup"
  get "discord/unlink_server", to: "discord#unlink_server"
  post "discord/unlink_server", to: "discord#unlink_server_action"
  get "discord/unlink_user", to: "discord#unlink_user"
  post "discord/unlink_user", to: "discord#unlink_user_action"
  post "discord/create_server_link", to: "discord#create_server_link"

  get "negative_events", to: "admin#negative_events"

  get "admin_task_size", to: "admin#task_size"
  get "admin_search", to: redirect("/admin/users")
  post "admin_search", to: redirect("/admin/users")

  resources :tours, only: [] do
    member do
      post "mark_complete"
      post "set_step"
    end
  end

  resources :recurring_donations, only: [:show, :edit, :update], path: "recurring" do
    member do
      post "cancel"
    end
  end

  resources :card_grants, only: [:show, :update], path: "grants", concerns: :commentable do
    member do
      post "activate"
      get "spending"
      post "clear_purpose"
    end

    scope module: "card_grant" do
      resource :pre_authorizations, only: [:show, :update] do
        member do
          post "clear_screenshots"
          post "organizer_approve"
          post "organizer_reject"
        end
      end
    end
  end

  match "/400", to: "errors#bad_request", via: :all
  match "/404", to: "errors#not_found", via: :all
  match "/500", to: "errors#internal_server_error", via: :all
  match "/504", to: "errors#timeout", via: :all
  get "timeout", to: "errors#timeout", via: :all

  Rack::Utils::HTTP_STATUS_CODES.keys.select { |c| c >= 400 }.each do |code|
    match "/#{code}", to: "errors#error", via: :all, code:
  end

  get "/search" => "search#index"

  resources :follows, only: [:destroy], controller: "event/follows"

  resources :announcements, except: [:index, :new] do
    member do
      post "publish"
    end
  end

  namespace "announcements" do
    resources :blocks, only: [:create, :edit, :update, :show]
  end

  scope module: "organizer_position_invite" do
    resources :links, path: "invite_links", only: :show do
      member do
        post "deactivate"
      end
    end

    resources :requests, path: "invite_requests", only: [:create] do
      member do
        post "approve"
        post "deny"
      end
    end
  end

  resources :payees, only: [] do
    member do
      get "choose_legal_entity"
      post "set_legal_entity"
      post "link_tax_legal_entity"
    end
  end

  resources :legal_entities, only: [:show, :create] do
    collection do
      post "create_from_tax_form"
    end

    member do
      post "replace"
    end
  end

  resources :tax_forms, only: [:show, :create], controller: "tax/forms" do
    member do
      get "electronic_consent"
      post "electronic_consent", action: :update_electronic_consent
      get "completed"
      post "discard"
      get "download"
    end
  end

  scope module: :event do
    get "apply", to: "applications#apply"

    resources :applications, only: [:index, :create, :show, :new, :update] do
      collection do
        get "start", to: "applications#create"
      end

      member do
        get "personal_info"
        get "project_info"
        get "videos"
        get "sign_agreement"
        get "agreement"
        get "review"
        get "submission"
        get "airtable"
        get "edit"
        get "unsubscribe"
        post "unsubscribe"
        post "submit"
        post "archive"
        post "unarchive"
        post "admin_approve"
        post "admin_reject"
        post "admin_activate"
        post "resend_to_cosigner"
        post "mark_videos_watched"
      end
    end
  end
  resources :affiliations, only: [:create, :update, :destroy], module: :event

  # Short link to the AI safety page. Must sit above the organization-slug catch-all below.
  # Keeps only known params so a crafted query string can't raise.
  get "ai-safety", to: redirect(status: 301) { |_params, req|
    query = req.query_parameters.select { |k, _| k.in?(%w[ref audience]) || k.start_with?("utm_") }.to_query
    query.empty? ? "/for/ai-safety" : "/for/ai-safety?#{query}"
  }

  get "/events" => "events#index"
  resources :events, except: [:new, :create, :edit], concerns: :commentable, path: "/" do

    # Loaded as Turbo frames on the home page
    get :team_stats
    get :recent_activity
    get :balance_transactions
    get :balance_chart
    get :merchants_chart
    get :categories_chart
    get :tags_chart
    get :users_chart
    get :money_flow_chart
    get :transaction_heatmap

    get "edit", to: redirect("/%{event_id}/settings")
    get "transactions"
    get "transactions_list"
    get "ledger"
    get "stats"
    get "merchants_filter"
    get "users_filter"
    put "toggle_hidden"
    post "claim_point_of_contact"
    post "create_sub_organization"

    post "remove_header_image"
    post "remove_background_image"
    post "remove_logo"

    get "team"
    get "google_workspace", to: "events#g_suite_overview", as: :g_suite_overview
    post "g_suite_create"
    put "g_suite_verify"
    get "google_workspace/bulk_upload", to: "g_suite_accounts#bulk_upload_form", as: :g_suite_accounts_bulk_upload
    post "google_workspace/bulk_upload", to: "g_suite_accounts#bulk_upload"
    get "google_workspace/bulk_upload_template", to: "g_suite_accounts#bulk_upload_template", as: :g_suite_accounts_bulk_upload_template
    get "emburse_cards", to: "events#emburse_card_overview", as: :emburse_cards_overview
    get "cards", to: "events#card_overview", as: :cards_overview
    get "cards/new", to: "stripe_cards#new"
    get "announcements", to: "events#announcement_overview", as: :announcement_overview
    get "announcements/new", to: "announcements#new"
    get "feed", to: "events#feed", as: :feed
    get "card_grants", to: "card_grants#index", as: :card_grant_overview
    get "card_grants/card_overview", to: "card_grants#card_index", as: :card_grant_card_overview
    get "card_grants/transaction_overview", to: "card_grants#transaction_index", as: :card_grant_transaction_overview
    get "card_grants/bulk_upload", to: "card_grants#bulk_upload_form", as: :card_grants_bulk_upload
    post "card_grants/bulk_upload", to: "card_grants#bulk_upload"
    get "card_grants/bulk_upload_template", to: "card_grants#bulk_upload_template", as: :card_grants_bulk_upload_template

    resources :follows, only: [:create], controller: "event/follows"

    get "transfers/new", to: "events#new_transfer"

    get "payments", to: "events#payments"

    resources :payments, only: [:new, :create]
    resources :payroll_positions, only: [:new, :create], controller: "payroll/positions"
    get "payroll_positions/*path", to: redirect { |params, req|
      path = "/payroll_positions/#{ActionDispatch::Journey::Router::Utils.escape_path(params[:path])}"
      req.query_string.present? ? "#{path}?#{req.query_string}" : path
    }
    resources :payees, only: [:index, :create, :update] do
      collection do
        get :check_email
      end
      member do
        post :archive
      end
    end

    get "async_balance"
    get "async_sub_organization_balance"
    get "async_sub_organization_balances"
    get "async_sub_organization_rows"
    get "reimbursements_pending_review_icon"
    get "contractors_pending_review_icon"

    get "documentation", to: redirect("/%{event_id}/documents", status: 302)
    get "transfers"
    get "payments"
    get "statements"
    get "statement_of_activity"
    get "promotions"
    get "reimbursements"
    get "employees"
    get "contractors"
    get "sub_organizations"
    get "sub_organizations/new", to: "suborganizations#new", as: :new_sub_organization
    get "donations", to: "events#donation_overview", as: :donation_overview
    get "activation_flow", to: "events#activation_flow", as: :activation_flow
    post "activate", to: "events#activate", as: :activate
    resources :disbursements, only: [:new, :create]
    resources :increase_checks, only: [:new, :create], path: "checks"
    resources :fees, only: [:create]
    resources :wires, only: [:new, :create]
    resources :wise_transfers, only: [:new, :create]
    resources :ach_transfers, only: [:new, :create]
    resources :g_suites, only: [:edit, :update]
    resources :documents, only: [:index]
    get "fiscal_sponsorship_letter", to: "documents#fiscal_sponsorship_letter"
    get "verification_letter", to: "documents#verification_letter"
    resources :invoices, only: [:new, :create, :index]
    get "contacts", to: "sponsors#event_index", as: :contacts
    get "sponsors", to: redirect(path: "/%{event_id}/contacts", status: 301)
    resources :tags, only: [:create, :update, :destroy] do
      post :set_index, on: :member
    end
    resources :event_tags, only: [:create, :destroy]
    resources :organizer_position_invites,
              only: [:new, :create],
              path: "invites"

    scope module: "organizer_position_invite" do
      resources :links,
                only: [:new, :create, :index],
                path: "invite_links",
                as: :invite_links
    end

    namespace :donation do
      resource :goals, only: [:create, :update]
      resource :tiers, only: [:create, :update, :destroy] do
        post :set_index, on: :member
      end
    end

    resources :recurring_donations, only: [:create], path: "recurring" do
      member do
        get "pay"
        get "finished"
      end
    end

    resources :check_deposits, only: [:index, :create], path: "check-deposits" do
      member do
        post "toggle_fronted"
        get "blurred_image/:side", to: "check_deposits#blurred_image", as: :blurred_image, constraints: { side: /front|back/ }
      end
    end

    resources :card_grants, only: [:new, :create], path: "card-grants" do
      member do
        post "topup"
        post "withdraw"
        post "cancel"
        post "convert_to_reimbursement_report"
        post "toggle_one_time_use"
        post "disable_pre_authorization"
        post "permit_merchant"

        get "edit/usage_restrictions", to: "card_grants#edit_usage_restrictions"
        get "edit/expiration", to: "card_grants#edit_expiration"
        get "edit/purpose", to: "card_grants#edit_purpose"
        get "edit/actions", to: "card_grants#edit_actions"
        get "edit/balance", to: "card_grants#edit_balance"
        get "edit/topup", to: "card_grants#edit_topup"
        get "edit/withdraw", to: "card_grants#edit_withdraw"
      end
    end

    resource :column_account_number, controller: "column/account_number", only: [:create, :update], path: "account-number"

    resources :organizer_positions, path: "team", only: [] do
      resources :organizer_position_deletion_requests, path: "removal-requests", as: "remove", only: [:new]

      scope module: "organizer_position" do
        namespace :spending do
          resources :controls, only: [:index, :create, :destroy] do
            resources :allowances, only: [:create], controller: "control/allowances"
          end
        end
      end
    end

    resources :payment_recipients, only: [:destroy]

    resources :scoped_tags, module: :event, only: [:create, :destroy] do
      member do
        post "toggle_tag"
      end
    end

    member do
      get "account-number", to: "events#account_number"
      get "account-number/reveal", to: "events#reveal_account_number", as: :reveal_account_number
      post "toggle_event_tag/:event_tag_id", to: "events#toggle_event_tag", as: :toggle_event_tag
      get "audit_log"
      post "validate_slug"
      get "termination"
      post "permit_merchant"
      post "request_call"
      post "hide_onboarding_message"
      get "sub_organizations/check_name", to: "events#check_sub_organization_name", as: :check_sub_organization_name

      get "settings(/:tab)", to: "events#edit", as: :edit
    end

    get "balance_by_date"
  end

  scope as: "referral", module: "referral" do
    resources :links, only: [:show], path: "referrals"
    resources :links, only: [:show], path: "from/*slug"
  end

  # rewrite old event urls to the new ones not prefixed by /events/
  get "/events/*path", to: redirect("/%{path}", status: 302)

  # Beware: Routes after "resources :events" might be overwritten by a
  # similarly named event
end
