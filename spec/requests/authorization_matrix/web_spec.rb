# frozen_string_literal: true

require "rails_helper"

# Who can open the busiest org pages today (by AppSignal traffic), so
# reworking their policies can't change it unnoticed.
RSpec.describe "Authorization matrix: web pages", type: :request do
  org_members = %i[reader member manager parent_reader parent_member parent_manager auditor admin]
  org_not_found = "We couldn’t find that organization!"
  funded = -> { authz_org(:with_positive_balance) }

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
    role_matrix(interface: :web, allowed: org_members, not_found: %i[signed_out outsider child_manager former_manager admin_pretending],
                authorizes: ->(event) { [:ledger?, event] }) do |_user, event|
      get event_ledger_path(event)
    end
  end

  describe "GET /:id/payments" do
    role_matrix(interface: :web, allowed: org_members,
                org_flags: ->(event) { Flipper.enable(:payments_contractors_refresh_2026_06_26, event) },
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
    let_it_be_on_org(:card_grant, org: funded) { |event| create(:card_grant, event:) }

    role_matrix(interface: :web, allowed: org_members, org: funded,
                authorizes: ->(_event) { [:show?, card_grant] }) do |_user, _event|
      get card_grant_path(card_grant)
    end
  end

  describe "GET /grants/:id/spending" do
    let_it_be_on_org(:card_grant, org: funded) { |event| create(:card_grant, event:) }

    # Allowed viewers who aren't the grantee are sent on to the grant page.
    role_matrix(interface: :web, allowed: org_members, org: funded,
                allowed_redirect: /\A\/grants\/[^\/]+\z/,
                authorizes: ->(_event) { [:spending?, card_grant] }) do |_user, _event|
      get spending_card_grant_path(card_grant)
    end
  end

  describe "GET /hcb/:id" do
    let_it_be_on_org(:hcb_code) { |event| create(:canonical_pending_transaction, event:, amount_cents: -1000).local_hcb_code }

    role_matrix(interface: :web, allowed: org_members, authorizes: ->(_event) { [:show?, hcb_code] }) do |_user, _event|
      get hcb_code_path(hcb_code)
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

  # A transparent org shows its pages to everyone. What belongs to one person
  # in it (a grant, a report) stays with the org's own people.
  describe "on a transparent org" do
    transparent = -> { authz_org(:with_positive_balance, transparent: true) }

    describe "GET /:id/team" do
      role_matrix(interface: :web, allowed: AuthorizationMatrix::PERSONAS, org: transparent,
                  authorizes: ->(event) { [:team?, event] }) do |_user, event|
        get event_team_path(event)
      end
    end

    describe "GET /:id/transfers" do
      role_matrix(interface: :web, allowed: AuthorizationMatrix::PERSONAS, org: transparent,
                  authorizes: ->(event) { [:transfers?, event] }) do |_user, event|
        get event_transfers_path(event)
      end
    end

    # The invoices tab is public, but it doesn't carry the invoice form, which
    # lists every sponsor's email and mailing address.
    describe "GET /:id/invoices" do
      before { allow_any_instance_of(Sponsor).to receive(:create_stripe_customer).and_return(true) }

      role_matrix(interface: :web, allowed: AuthorizationMatrix::PERSONAS, org: transparent,
                  authorizes: ->(event) { [:invoices?, event] }) do |user, event|
        sponsor = create(:sponsor, event:, contact_email: "sponsor-contact@example.com")
        create(:invoice, sponsor:)
        get event_invoices_path(event)
        unless Authz.for(user).allowed_to?(:auditor_or_reader?, event)
          expect(response.body).not_to include("sponsor-contact@example.com")
        end
      end
    end

    describe "GET /:id/invoices/new" do
      role_matrix(interface: :web, allowed: org_members, org: transparent,
                  authorizes: ->(_event) { [:new?, Invoice] }) do |_user, event|
        get new_event_invoice_path(event)
      end
    end

    describe "GET /grants/:id" do
      let_it_be_on_org(:card_grant, org: transparent) { |event| create(:card_grant, event:) }

      role_matrix(interface: :web, allowed: org_members, org: transparent,
                  authorizes: ->(_event) { [:show?, card_grant] }) do |_user, _event|
        get card_grant_path(card_grant)
      end
    end

    describe "GET /hcb/:id" do
      let_it_be_on_org(:hcb_code, org: transparent) { |event| create(:canonical_pending_transaction, event:, amount_cents: -1000).local_hcb_code }

      role_matrix(interface: :web, allowed: org_members, org: transparent,
                  authorizes: ->(_event) { [:show?, hcb_code] }) do |_user, _event|
        get hcb_code_path(hcb_code)
      end
    end

    describe "GET /reimbursement/reports/:id" do
      role_matrix(interface: :web, allowed: org_members, org: transparent,
                  authorizes: ->(_event) { [:show?, @report] }) do |_user, event|
        get reimbursement_report_path(@report = create(:reimbursement_report, event:))
      end
    end
  end
end
