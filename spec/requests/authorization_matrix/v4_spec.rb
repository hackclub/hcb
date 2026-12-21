# frozen_string_literal: true

require "rails_helper"

# Who can call the busiest v4 endpoints today (by AppSignal traffic). With a
# plain token, staff get no more than outsiders: their powers need an admin
# scope (see ApiAdminContext). Each endpoint is also checked with an admin:read
# token, where staff get in and outsiders still don't.
RSpec.describe "Authorization matrix: v4 API", type: :request do
  org_members = %i[reader member manager parent_reader parent_member parent_manager]
  staff = %i[auditor admin admin_pretending]

  def hcb_code_in(event) = create(:canonical_pending_transaction, event:, amount_cents: -1000).local_hcb_code

  funded = -> { authz_org(:with_positive_balance) }

  # The endpoint's matrix with a plain token, then staff with an admin token.
  define_singleton_method(:v4_matrix) do |authorizes:, org: nil, admin_scopes: "read admin:read", &request|
    role_matrix(interface: :v4, allowed: org_members, org:, authorizes:) do |user, event|
      instance_exec(event, authz_v4_headers(user), &request)
    end

    describe "with a #{admin_scopes} token" do
      role_matrix(interface: :v4, allowed: staff, personas: staff + %i[outsider], org:) do |user, event|
        instance_exec(event, authz_v4_headers(user, scopes: admin_scopes), &request)
      end
    end
  end

  {
    "GET /organizations/:id/transactions" => [:show_in_v4?, ->(event, headers) { get transactions_api_v4_event_path(event), headers: }],
    "GET /organizations/:id/card_grants"  => [:transfers_in_v4?, ->(event, headers) { get api_v4_event_card_grants_path(event), headers: }],
    "GET /organizations/:id/cards"        => [:card_overview_in_v4?, ->(event, headers) { get api_v4_event_stripe_cards_path(event), headers: }],
  }.each do |name, (rule, request)|
    describe name do
      v4_matrix(authorizes: ->(event) { [rule, event] }, &request)
    end
  end

  describe "GET /organizations/:id/sub_organizations" do
    v4_matrix(org: -> { authz_org.tap { create(:event, parent: it) } },
              authorizes: ->(event) { [:sub_organizations_in_v4?, event] }) do |event, headers|
      get sub_organizations_api_v4_event_path(event), headers:
    end
  end

  describe "GET /card_grants/:id" do
    let_it_be_on_org(:card_grant, org: funded) { |event| create(:card_grant, event:) }

    v4_matrix(org: funded, authorizes: ->(_event) { [:show?, card_grant] }) do |_event, headers|
      get api_v4_card_grant_path(card_grant.public_id), headers:
    end
  end

  describe "GET /card_grants/:id/transactions" do
    let_it_be_on_org(:card_grant, org: funded) { |event| create(:card_grant, event:) }

    v4_matrix(org: funded, authorizes: ->(_event) { [:transactions?, card_grant] }) do |_event, headers|
      get transactions_api_v4_card_grant_path(card_grant.public_id), headers:
    end
  end

  describe "GET /organizations/:id/transactions/:id/comments" do
    let_it_be_on_org(:hcb_code) { |event| hcb_code_in(event) }

    # CommentsController scopes admin tokens to comments.
    v4_matrix(admin_scopes: "read admin:comments:read", authorizes: ->(_event) { [:show?, hcb_code] }) do |event, headers|
      get api_v4_event_transaction_comments_path(event, hcb_code.public_id), headers:
    end
  end

  describe "GET /organizations/:id/transactions/:id/receipts" do
    let_it_be_on_org(:hcb_code) { |event| hcb_code_in(event) }

    v4_matrix(authorizes: ->(_event) { [:show?, hcb_code] }) do |event, headers|
      get api_v4_event_transaction_receipts_path(event, hcb_code.public_id), headers:
    end
  end

  # v4 ignores transparency: a token gets what its user's roles give, so a
  # transparent org answers exactly like a private one.
  describe "on a transparent org" do
    transparent = -> { authz_org(:with_positive_balance, transparent: true) }

    {
      "GET /organizations/:id"              => [:show_in_v4?, ->(event, headers) { get api_v4_event_path(event), headers: }],
      "GET /organizations/:id/transactions" => [:show_in_v4?, ->(event, headers) { get transactions_api_v4_event_path(event), headers: }],
      "GET /organizations/:id/card_grants"  => [:transfers_in_v4?, ->(event, headers) { get api_v4_event_card_grants_path(event), headers: }],
      "GET /organizations/:id/cards"        => [:card_overview_in_v4?, ->(event, headers) { get api_v4_event_stripe_cards_path(event), headers: }],
    }.each do |name, (rule, request)|
      describe name do
        role_matrix(interface: :v4, allowed: org_members, org: transparent, authorizes: ->(event) { [rule, event] }) do |user, event|
          instance_exec(event, authz_v4_headers(user), &request)
        end
      end
    end

    describe "GET /organizations/:id/invoices" do
      before { allow_any_instance_of(Sponsor).to receive(:create_stripe_customer).and_return(true) }

      role_matrix(interface: :v4, allowed: org_members, org: transparent) do |user, event|
        create(:invoice, sponsor: create(:sponsor, event:))
        get api_v4_invoices_path(event_id: event.public_id), headers: authz_v4_headers(user)
      end
    end

    describe "GET /organizations/:id/sub_organizations" do
      role_matrix(interface: :v4, allowed: org_members,
                  org: -> { authz_org(transparent: true).tap { create(:event, parent: it, is_public: true) } },
                  authorizes: ->(event) { [:sub_organizations_in_v4?, event] }) do |user, event|
        get sub_organizations_api_v4_event_path(event), headers: authz_v4_headers(user)
      end
    end

    describe "GET /card_grants/:id" do
      let_it_be_on_org(:card_grant, org: transparent) { |event| create(:card_grant, event:) }

      role_matrix(interface: :v4, allowed: org_members, org: transparent, authorizes: ->(_event) { [:show?, card_grant] }) do |user, _event|
        get api_v4_card_grant_path(card_grant.public_id), headers: authz_v4_headers(user)
      end
    end

    describe "GET /organizations/:id/transactions/:id/comments" do
      let_it_be_on_org(:hcb_code, org: transparent) { |event| hcb_code_in(event) }

      role_matrix(interface: :v4, allowed: org_members, org: transparent, authorizes: ->(_event) { [:show?, hcb_code] }) do |user, event|
        get api_v4_event_transaction_comments_path(event, hcb_code.public_id), headers: authz_v4_headers(user)
      end
    end
  end

  # Staff powers come from the token, and a scope for one resource
  # (admin:comments:read) works on that resource only. The admin:read and
  # admin:comments:read rows that let staff in are in the endpoint matrices.
  describe "staff tokens" do
    describe "GET /organizations/:id/transactions/:id/receipts with an admin:comments:read token" do
      role_matrix(interface: :v4, personas: staff + %i[outsider], allowed: []) do |user, event|
        get api_v4_event_transaction_receipts_path(event, hcb_code_in(event).public_id), headers: authz_v4_headers(user, scopes: "read admin:comments:read")
      end
    end

    describe "GET /organizations/:id with an admin:comments:read token" do
      role_matrix(interface: :v4, personas: staff + %i[outsider], allowed: []) do |user, event|
        get api_v4_event_path(event), headers: authz_v4_headers(user, scopes: "read admin:comments:read")
      end
    end
  end

  describe "GET /organizations/:id with a revoked token" do
    it "refuses a manager" do
      event = authz_org
      token = create(:api_token, user: authz_user(:manager, event), scopes: "read write")
      token.revoke

      get api_v4_event_path(event), headers: { "Authorization" => "Bearer #{token.plaintext_token}" }

      expect(response).to have_http_status(:unauthorized)
    end
  end
end
