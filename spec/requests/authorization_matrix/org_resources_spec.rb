# frozen_string_literal: true

require "rails_helper"

# Who gets through the contact, tag, follow and announcement pages and
# endpoints.
RSpec.describe "Authorization matrix for contacts, tags, follows and announcements", type: :request do
  org_roles = %i[reader member manager parent_reader parent_member parent_manager]
  # A member or manager of the org, or a manager of an ancestor.
  members = %i[member manager parent_manager]

  before do
    # Saving a contact creates its Stripe customer.
    allow_any_instance_of(Sponsor).to receive(:create_stripe_customer).and_return(true)
  end

  # AnnouncementPolicy#edit? compares the author with HCB's system user.
  system_user = -> { allow(User).to receive(:system_user).and_return(create(:user)) }

  describe "GET /contacts/:id on a transparent org" do
    # "sponsors can never be seen in transparency mode"
    role_matrix(
      interface: :web,
      org: -> { authz_org(transparent: true) },
      allowed: org_roles + %i[auditor admin],
      authorizes: ->(event) { [:show?, event.sponsors.first] },
    ) { |_user, event| get sponsor_path(create(:sponsor, event:)) }
  end

  describe "GET /api/v4/sponsors/:id" do
    role_matrix(interface: :v4, allowed: org_roles) do |user, event|
      get api_v4_sponsor_path(create(:sponsor, event:).public_id), headers: authz_v4_headers(user)
    end
  end

  describe "GET /api/v4/sponsors/:id with an admin:read token" do
    role_matrix(interface: :v4, allowed: org_roles + %i[auditor admin admin_pretending]) do |user, event|
      get api_v4_sponsor_path(create(:sponsor, event:).public_id), headers: authz_v4_headers(user, scopes: "read write admin:read")
    end
  end

  describe "GET /api/v4/tags/:id on a transparent org" do
    role_matrix(interface: :v4, org: -> { authz_org(transparent: true) }, allowed: org_roles) do |user, event|
      get api_v4_tag_path(create(:tag, event:).public_id), headers: authz_v4_headers(user, scopes: "read write tags:read")
    end
  end

  describe "GET /api/v4/tags/:id with an admin:read token" do
    role_matrix(interface: :v4, allowed: org_roles + %i[auditor admin admin_pretending]) do |user, event|
      get api_v4_tag_path(create(:tag, event:).public_id), headers: authz_v4_headers(user, scopes: "read write tags:read admin:read")
    end
  end

  describe "DELETE /api/v4/tags/:id" do
    role_matrix(interface: :v4, allowed: members) do |user, event|
      delete api_v4_tag_path(create(:tag, event:).public_id), headers: authz_v4_headers(user, scopes: "read write tags:write")
    end
  end

  describe "DELETE /api/v4/tags/:id with an admin:read token" do
    # Looking isn't deleting.
    role_matrix(interface: :v4, allowed: members) do |user, event|
      delete api_v4_tag_path(create(:tag, event:).public_id), headers: authz_v4_headers(user, scopes: "read write tags:write admin:read")
    end
  end

  describe "DELETE /api/v4/tags/:id with an admin:write token" do
    role_matrix(interface: :v4, allowed: members + %i[admin admin_pretending]) do |user, event|
      delete api_v4_tag_path(create(:tag, event:).public_id), headers: authz_v4_headers(user, scopes: "read write tags:write admin:write")
    end
  end

  describe "DELETE /follows/:id (someone else's follow)" do
    role_matrix(
      interface: :web,
      allowed: %i[manager parent_manager admin],
      allowed_redirect: /\A\/[^\/]+\z/,
      authorizes: ->(_event) { [:destroy?, Event::Follow] },
    ) do |_user, event|
      delete follow_path(Event::Follow.create!(event:, user: create(:user)))
    end
  end

  describe "DELETE /follows/:id (the persona's own follow)" do
    role_matrix(
      interface: :web,
      allowed: AuthorizationMatrix::PERSONAS - %i[signed_out],
      allowed_redirect: /\A\/[^\/]+\z/,
    ) do |user, event|
      delete follow_path(Event::Follow.create!(event:, user: user || create(:user)))
    end
  end

  describe "GET /announcements/:id (published, on a private org)" do
    # Published announcements are public, whatever the org's transparency,
    # unless it's in demo mode.
    role_matrix(interface: :web, allowed: AuthorizationMatrix::PERSONAS) do |_user, event|
      instance_exec(&system_user)
      get announcement_path(Announcement.create!(event:, author: create(:user), title: "News", content: {}, aasm_state: "published", published_at: Time.current))
    end
  end

  describe "GET /announcements/:id (published, on a transparent org in demo mode)" do
    role_matrix(
      interface: :web,
      org: -> { authz_org(:demo_mode, transparent: true) },
      allowed: org_roles + %i[auditor admin],
    ) do |_user, event|
      instance_exec(&system_user)
      get announcement_path(Announcement.create!(event:, author: create(:user), title: "News", content: {}, aasm_state: "published", published_at: Time.current))
    end
  end

  describe "GET /announcements/:id (a draft on a transparent org)" do
    role_matrix(
      interface: :web,
      org: -> { authz_org(transparent: true) },
      allowed: org_roles + %i[auditor admin],
    ) do |_user, event|
      instance_exec(&system_user)
      get announcement_path(Announcement.create!(event:, author: create(:user), title: "Draft", content: {}))
    end
  end
end
