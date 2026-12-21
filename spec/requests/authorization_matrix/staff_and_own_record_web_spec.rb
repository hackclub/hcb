# frozen_string_literal: true

require "rails_helper"

# Who gets through the web endpoints behind the staff-only and own-record
# policies, and which rule each endpoint asks, so a change to those policies
# or controllers can't change it unnoticed.
RSpec.describe "Authorization matrix: staff-only and own-record endpoints", type: :request do
  team = %i[reader member manager]

  # Reloaded: creating the transaction caches its `event` as nil, before the mapping exists.
  def ct_on(event) = create(:canonical_event_mapping, event:).canonical_transaction.reload
  def cpt_on(event) = create(:canonical_pending_event_mapping, event:).canonical_pending_transaction

  # A mapping whose fee starts as `reason`.
  def mapping_with_fee(event, reason:)
    create(:canonical_event_mapping, event:, canonical_transaction: create(:canonical_transaction, amount_cents: 1000)).tap do |mapping|
      mapping.reload.fee.update!(reason:)
    end
  end

  # Built once on the shared org and found again in each example. Examples
  # that change them (a category, a fee) roll back after themselves.
  let_it_be_on_org(:shared_ct) { |event| ct_on(event) }
  let_it_be_on_org(:shared_cpt) { |event| cpt_on(event) }

  describe "GET /canonical_transactions/:id" do
    role_matrix(interface: :web, allowed: team + %i[auditor admin], allowed_redirect: /\A\/deprecated\/transactions\/\d+\z/,
                authorizes: ->(_event) { [:show?, @ct] }) do |_user, _event|
      get canonical_transaction_path(@ct = shared_ct)
    end
  end

  describe "POST /canonical_transactions/:id/set_category" do
    role_matrix(interface: :web, allowed: %i[admin], allowed_redirect: /\A\/canonical_transactions\/\d+\z/,
                authorizes: ->(_event) { [:set_category?, @ct] }) do |user, _event|
      post set_category_canonical_transaction_path(@ct = shared_ct), params: { canonical_transaction: { category_slug: "rent" } }

      expect(@ct.reload.category&.slug).to eq(user&.admin? ? "rent" : nil)
    end
  end

  # Waiving a fee gives the org HCB's revenue: admins only, not the org's own team.
  describe "POST /canonical_transactions/:id/waive_fee" do
    let_it_be_on_org(:revenue_mapping) { |event| mapping_with_fee(event, reason: :revenue) }

    role_matrix(interface: :web, allowed: %i[admin], allowed_redirect: /\A\/deprecated\/transactions\/\d+\z/) do |user, _event|
      mapping = revenue_mapping

      post waive_fee_canonical_transaction_path(mapping.canonical_transaction)

      expect(mapping.fee.reload.reason).to eq(user&.admin? ? "revenue_waived" : "revenue")
    end
  end

  describe "POST /canonical_transactions/:id/unwaive_fee" do
    let_it_be_on_org(:waived_mapping) { |event| mapping_with_fee(event, reason: :revenue_waived) }

    role_matrix(interface: :web, allowed: %i[admin], allowed_redirect: /\A\/deprecated\/transactions\/\d+\z/) do |user, _event|
      mapping = waived_mapping

      post unwaive_fee_canonical_transaction_path(mapping.canonical_transaction)

      expect(mapping.fee.reload.reason).to eq(user&.admin? ? "revenue" : "revenue_waived")
    end
  end

  describe "GET /canonical_pending_transactions/:id" do
    role_matrix(interface: :web, allowed: team + %i[auditor admin], authorizes: ->(_event) { [:show?, @cpt] }) do |_user, _event|
      get canonical_pending_transaction_path(@cpt = shared_cpt)
    end
  end

  describe "POST /canonical_pending_transactions/:id/set_category" do
    role_matrix(interface: :web, allowed: %i[admin], allowed_redirect: /\A\/canonical_pending_transactions\/\d+\z/,
                authorizes: ->(_event) { [:set_category?, @cpt] }) do |_user, _event|
      post set_category_canonical_pending_transaction_path(@cpt = shared_cpt), params: { canonical_pending_transaction: { category_slug: "rent" } }
    end
  end

  # Charges the org a fee.
  describe "POST /:event_id/fees" do
    role_matrix(interface: :web, allowed: %i[admin], allowed_redirect: /\/settings\/admin\z/,
                authorizes: ->(_event) { [:create?, Fee] }) do |user, event|
      expect { post event_fees_path(event), params: { fee: { amount: "12.34", memo: "Late paperwork" } } }
        .to change(Fee, :count).by(user&.admin? ? 1 : 0)
    end
  end

  describe "DELETE /:event_id/event_tags/:id" do
    role_matrix(interface: :web, allowed: %i[admin], allowed_redirect: /\/settings\/admin\z/,
                authorizes: ->(_event) { [:destroy?, @tag] }) do |user, event|
      @tag = EventTag.create!(name: "Matrix tag")

      expect { delete event_event_tag_path(event, @tag) }.to change(EventTag, :count).by(user&.admin? ? -1 : 0)
    end
  end

  describe "POST /:event_id/event_tags" do
    role_matrix(interface: :web, allowed: %i[admin], allowed_redirect: /\/settings\/admin\z/,
                authorizes: ->(_event) { [:create?, EventTag] }) do |_user, event|
      post event_event_tags_path(event), params: { name: "Matrix tag" }
    end
  end

  describe "POST /users/make_oauth_authorization_eternal/:id" do
    role_matrix(interface: :web, allowed: %i[admin], allowed_redirect: /\A\/users\/[^\/]+\/security\z/,
                authorizes: ->(_event) { [:make_eternal?, @token] }) do |user, _event|
      @token = create(:api_token, user: create(:user), expires_in: 2.hours)

      post make_authorization_eternal_users_path(@token)

      expect(@token.reload.expires_in).to eq(user&.admin? ? nil : 2.hours.to_i)
    end
  end

  describe "POST /tours/:id/mark_complete" do
    context "for someone else's tour" do
      role_matrix(interface: :web, allowed: [], authorizes: ->(_event) { [:mark_complete?, @tour] }) do |_user, event|
        @tour = Tour.create!(name: "welcome", tourable: create(:organizer_position, event:))

        post mark_complete_tour_path(@tour)

        expect(@tour.reload.active).to be(true)
      end
    end

    it "lets the tour's owner finish it" do
      position = create(:organizer_position, event: authz_org)
      tour = Tour.create!(name: "welcome", tourable: position)
      authz_sign_in(position.user)

      post mark_complete_tour_path(tour)

      expect(response).to have_http_status(:no_content)
      expect(tour.reload.active).to be(false)
    end
  end

  describe "POST /tours/:id/set_step" do
    context "for someone else's tour" do
      role_matrix(interface: :web, allowed: [], authorizes: ->(_event) { [:set_step?, @tour] }) do |_user, event|
        @tour = Tour.create!(name: "welcome", tourable: create(:organizer_position, event:))

        post set_step_tour_path(@tour), params: { step: 3 }

        expect(@tour.reload.step).to eq(0)
      end
    end

    it "lets the tour's owner move it on" do
      position = create(:organizer_position, event: authz_org)
      tour = Tour.create!(name: "welcome", tourable: position)
      authz_sign_in(position.user)

      post set_step_tour_path(tour), params: { step: 3 }

      expect(response).to have_http_status(:no_content)
      expect(tour.reload.step).to eq(3)
    end
  end
end
