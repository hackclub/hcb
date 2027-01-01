# frozen_string_literal: true

require "rails_helper"

RSpec.describe InvoicePolicy, type: :policy do
  team = %i[reader member manager parent_reader parent_member parent_manager auditor admin]
  record = ->(event) { Invoice.new.tap { it.association(:event).target = event } }

  describe "show? on a transparent org" do
    rule_matrix :show?, record:, org: -> { authz_org(transparent: true) }, web: AuthorizationMatrix::PERSONAS
  end

  describe "show? on a transparent org in demo mode" do
    rule_matrix :show?, record:, org: -> { authz_org(:demo_mode, transparent: true) }, web: team
  end
end
