# frozen_string_literal: true

require "rails_helper"

# Who can call the busiest v4 endpoints today (by AppSignal traffic). With a
# plain token, staff get no more than outsiders: their powers need an admin
# scope (see ApiAdminContext).
RSpec.describe "Authorization matrix: v4 API", type: :request do
  org_members = %i[reader member manager parent_reader parent_member parent_manager]

  def hcb_code_in(event) = create(:canonical_pending_transaction, event:, amount_cents: -1000).local_hcb_code

  {
    "GET /organizations/:id/transactions" => [:show_in_v4?, ->(event, headers) { get transactions_api_v4_event_path(event), headers: }],
    "GET /organizations/:id/card_grants"  => [:transfers_in_v4?, ->(event, headers) { get api_v4_event_card_grants_path(event), headers: }],
    "GET /organizations/:id/cards"        => [:card_overview_in_v4?, ->(event, headers) { get api_v4_event_stripe_cards_path(event), headers: }],
  }.each do |name, (rule, request)|
    describe name do
      role_matrix(interface: :v4, allowed: org_members, authorizes: ->(event) { [rule, event] }) do |user, event|
        instance_exec(event, authz_v4_headers(user), &request)
      end
    end
  end

  describe "GET /organizations/:id/sub_organizations" do
    role_matrix(interface: :v4, allowed: org_members,
                org: -> { authz_org.tap { create(:event, parent: it) } },
                authorizes: ->(event) { [:sub_organizations_in_v4?, event] }) do |user, event|
      get sub_organizations_api_v4_event_path(event), headers: authz_v4_headers(user)
    end
  end

  describe "GET /card_grants/:id" do
    role_matrix(interface: :v4, allowed: org_members, org: -> { authz_org(:with_positive_balance) },
                authorizes: ->(_event) { [:show?, @card_grant] }) do |user, event|
      @card_grant = create(:card_grant, event:)
      get api_v4_card_grant_path(@card_grant.public_id), headers: authz_v4_headers(user)
    end
  end

  describe "GET /card_grants/:id/transactions" do
    role_matrix(interface: :v4, allowed: org_members, org: -> { authz_org(:with_positive_balance) },
                authorizes: ->(_event) { [:transactions?, @card_grant] }) do |user, event|
      @card_grant = create(:card_grant, event:)
      get transactions_api_v4_card_grant_path(@card_grant.public_id), headers: authz_v4_headers(user)
    end
  end

  describe "GET /organizations/:id/transactions/:id/comments" do
    role_matrix(interface: :v4, allowed: org_members, authorizes: ->(_event) { [:show?, @hcb_code] }) do |user, event|
      @hcb_code = hcb_code_in(event)
      get api_v4_event_transaction_comments_path(event, @hcb_code.public_id), headers: authz_v4_headers(user)
    end
  end

  describe "GET /organizations/:id/transactions/:id/receipts" do
    role_matrix(interface: :v4, allowed: org_members, authorizes: ->(_event) { [:show?, @hcb_code] }) do |user, event|
      @hcb_code = hcb_code_in(event)
      get api_v4_event_transaction_receipts_path(event, @hcb_code.public_id), headers: authz_v4_headers(user)
    end
  end
end
