# frozen_string_literal: true

require "rails_helper"

# Exercises role_matrix (spec/support/authorization_matrix.rb) against the org
# page, so every persona is covered on the web and in v4.
RSpec.describe "Authorization matrix helpers", type: :request do
  # events#show rescues the denial itself and pretends the org doesn't exist.
  org_not_found = "We couldn’t find that organization!"

  describe "GET /:id (private org page)" do
    role_matrix(
      interface: :web,
      allowed: %i[reader member manager parent_reader parent_member parent_manager auditor admin],
      denied_flash: org_not_found
    ) do |_user, event|
      get event_path(event)
    end
  end

  describe "GET /:id (transparent org page)" do
    role_matrix(
      interface: :web,
      allowed: AuthorizationMatrix::PERSONAS,
      org: -> { authz_org(transparent: true) }
    ) do |_user, event|
      get event_path(event)
    end
  end

  describe "GET /:id (transparent org in demo mode)" do
    role_matrix(
      interface: :web,
      allowed: %i[reader member manager parent_reader parent_member parent_manager auditor admin],
      org: -> { authz_org(:demo_mode, transparent: true) },
      denied_flash: org_not_found
    ) do |_user, event|
      get event_path(event)
    end
  end

  describe "GET /api/v4/organizations/:id" do
    # v4 ignores transparency (`show_in_v4?`). Staff powers need an admin
    # scope on the token (ApiAdminContext), so with a plain token auditors and
    # admins are refused like outsiders.
    role_matrix(
      interface: :v4,
      allowed: %i[reader member manager parent_reader parent_member parent_manager]
    ) do |user, event|
      get api_v4_event_path(event), headers: authz_v4_headers(user)
    end
  end

  describe "authorizes:" do
    # What a controller does with a policy: `authorize! record, to: rule`.
    let(:caller_class) do
      Class.new do
        include ActionPolicy::Behaviour

        authorize :user
        attr_reader :user

        def authorization_namespace = Authz
      end
    end

    before do
      stub_const("EventPolicy", Class.new(ApplicationPolicy) do
        alias_rule :transactions?, to: :show?

        def show? = true
        def update? = true
      end)
    end

    it "finds a rule Action Policy checked through an alias, under the name the controller used" do
      event = create(:event)
      checks = authz_checks { caller_class.new.authorize!(event, to: :transactions?) }

      expect(authz_checked?(checks, :transactions?, event)).to be(true)
      expect(authz_checked?(checks, :transactions?, Event)).to be(true)
    end

    it "doesn't mistake one rule for another, or one record for another" do
      event = create(:event)
      checks = authz_checks { caller_class.new.authorize!(event, to: :show?) }

      expect(authz_checked?(checks, :update?, event)).to be(false)
      expect(authz_checked?(checks, :no_such_rule?, event)).to be(false)
      expect(authz_checked?(checks, :show?, create(:event))).to be(false)
    end
  end

  describe "GET /api/v4/organizations/:id with an admin:read token" do
    role_matrix(
      interface: :v4,
      personas: %i[auditor admin admin_pretending outsider],
      allowed: %i[auditor admin admin_pretending]
    ) do |user, event|
      get api_v4_event_path(event), headers: authz_v4_headers(user, scopes: "read admin:read")
    end
  end
end
