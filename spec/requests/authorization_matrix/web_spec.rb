# frozen_string_literal: true

require "rails_helper"

# Who can open the busiest org pages today (by AppSignal traffic), so moving
# their policies to Authz can't change it unnoticed.
RSpec.describe "Authorization matrix: web pages", type: :request do
  org_members = %i[reader member manager parent_reader parent_member parent_manager auditor admin]
  org_not_found = "We couldn’t find that organization!"

  {
    "GET /:id"                   => [:show?, ->(event) { get event_path(event) }, org_not_found],
    "GET /:id/transactions"      => [:transactions?, ->(event) { get event_transactions_path(event) }, org_not_found],
    "GET /:id/transactions_list" => [:transactions_list?, ->(event) { get event_transactions_list_path(event) }, org_not_found],
    "GET /:id/cards"             => [:card_overview?, ->(event) { get event_cards_overview_path(event) }],
    "GET /:id/team"              => [:team?, ->(event) { get event_team_path(event) }],
    "GET /:id/donations"         => [:donation_overview?, ->(event) { get event_donation_overview_path(event) }],
    "GET /:id/transfers"         => [:transfers?, ->(event) { get event_transfers_path(event) }],
    "GET /:id/invoices"          => [:invoices?, ->(event) { get event_invoices_path(event) }],
    "GET /exports/:id.csv"       => [:show?, ->(event) { get transactions_exports_path(event, format: :csv) }],
  }.each do |name, (rule, request, denied_flash)|
    describe name do
      role_matrix(interface: :web, allowed: org_members, denied_flash:, authorizes: ->(event) { [rule, event] }) do |_user, event|
        instance_exec(event, &request)
      end
    end
  end

  describe "GET /:id/ledger" do
    role_matrix(interface: :web, allowed: org_members, not_found: %i[signed_out outsider child_manager admin_pretending],
                authorizes: ->(event) { [:ledger?, event] }) do |_user, event|
      get event_ledger_path(event)
    end
  end

  describe "GET /:id/payments" do
    role_matrix(interface: :web, allowed: org_members,
                org: -> { authz_org.tap { Flipper.enable(:payments_contractors_refresh_2026_06_26, it) } },
                authorizes: ->(event) { [:payments?, event] }) do |_user, event|
      get event_payments_path(event)
    end
  end

  describe "GET /:id/card_grants" do
    role_matrix(interface: :web, allowed: org_members,
                org: -> { authz_org(:with_positive_balance).tap { create(:card_grant, event: it) } },
                authorizes: ->(event) { [:card_grant_overview?, event] }) do |_user, event|
      get event_card_grant_overview_path(event)
    end
  end

  describe "GET /grants/:id" do
    role_matrix(interface: :web, allowed: org_members, org: -> { authz_org(:with_positive_balance) },
                authorizes: ->(_event) { [:show?, @card_grant] }) do |_user, event|
      get card_grant_path(@card_grant = create(:card_grant, event:))
    end
  end

  describe "GET /grants/:id/spending" do
    # Allowed viewers who aren't the grantee are sent on to the grant page.
    role_matrix(interface: :web, allowed: org_members, org: -> { authz_org(:with_positive_balance) },
                allowed_redirect: /\A\/grants\/[^\/]+\z/,
                authorizes: ->(_event) { [:spending?, @card_grant] }) do |_user, event|
      get spending_card_grant_path(@card_grant = create(:card_grant, event:))
    end
  end

  describe "GET /hcb/:id" do
    role_matrix(interface: :web, allowed: org_members, authorizes: ->(_event) { [:show?, @hcb_code] }) do |_user, event|
      get hcb_code_path(@hcb_code = create(:canonical_pending_transaction, event:, amount_cents: -1000).local_hcb_code)
    end
  end

  describe "GET /transactions/:id" do
    role_matrix(interface: :web, allowed: org_members, authorizes: ->(_event) { [:show?, @item] }) do |_user, event|
      @item = create(:ledger_item)
      Ledger::Mapping.create!(ledger: event.ledger, ledger_item: @item, on_primary_ledger: true)
      get ledger_item_path(@item)
    end
  end

  describe "GET /reimbursement/reports/:id" do
    role_matrix(interface: :web, allowed: org_members, authorizes: ->(_event) { [:show?, @report] }) do |_user, event|
      get reimbursement_report_path(@report = create(:reimbursement_report, event:))
    end
  end
end
