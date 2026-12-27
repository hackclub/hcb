# frozen_string_literal: true

require "rails_helper"

# Who can open someone else's account, legal entity and tax form today. None
# of these belong to an org, so only staff get in, and nobody but the taxpayer
# downloads a tax form.
RSpec.describe "Authorization matrix: accounts and legal entities", type: :request do
  auditors = %i[auditor admin]

  describe "someone else's account" do
    before { @account = create(:user) }

    {
      "GET /users/:id/edit"          => [:edit?, -> { get edit_user_path(@account) }],
      "GET /users/:id/security"      => [:edit_security?, -> { get security_user_path(@account) }],
      "GET /users/:id/admin_details" => [:admin_details?, -> { get admin_details_user_path(@account) }],
      "GET /users/:id/audit_log"     => [:audit_log?, -> { get audit_log_user_path(@account) }],
    }.each do |name, (rule, request)|
      describe name do
        role_matrix(interface: :web, allowed: auditors, authorizes: ->(_event) { [rule, @account] }) { instance_exec(&request) }
      end
    end

    describe "DELETE /users/:id/logout_all" do
      role_matrix(interface: :web, allowed: %i[admin], allowed_redirect: /\A\/users\/[^\/]+\/security\z/,
                  authorizes: ->(_event) { [:logout_all?, @account] }) do
        delete logout_all_user_path(@account)
      end
    end
  end

  describe "someone else's legal entity" do
    before { @entity = create(:legal_entity_user).legal_entity }

    describe "GET /legal_entities/:id" do
      role_matrix(interface: :web, allowed: auditors, authorizes: ->(_event) { [:show?, @entity] }) do
        get legal_entity_path(@entity)
      end
    end

    describe "GET /tax_forms/:id/download" do
      before { @form = create(:tax_form, :completed, legal_entity: @entity) }

      role_matrix(interface: :web, allowed: [], authorizes: ->(_event) { [:download?, @form] }) do
        get download_tax_form_path(@form)
      end
    end
  end

  describe "GET /api/v4/users/:id" do
    before { @account = create(:user) }

    # Without the admin scope everyone is turned away before the policy is asked.
    role_matrix(interface: :v4, allowed: []) do |user|
      get api_v4_user_path(@account.public_id), headers: authz_v4_headers(user)
    end

    describe "with a read admin:read token" do
      staff = %i[auditor admin admin_pretending]

      role_matrix(interface: :v4, allowed: staff, personas: staff, authorizes: ->(_event) { [:show?, @account] }) do |user|
        get api_v4_user_path(@account.public_id), headers: authz_v4_headers(user, scopes: "read admin:read")
      end

      # The scope alone isn't enough: someone who isn't staff is turned away
      # by the admin gate, before the policy is asked.
      role_matrix(interface: :v4, allowed: [], personas: %i[outsider]) do |user|
        get api_v4_user_path(@account.public_id), headers: authz_v4_headers(user, scopes: "read admin:read")
      end
    end
  end
end
