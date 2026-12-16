# frozen_string_literal: true

require "rails_helper"

# Who may do what with a check deposit, on the web and in v4.
RSpec.describe Authz::CheckDepositPolicy, type: :policy do
  theirs = ->(event) { CheckDeposit.new(event:, created_by: create(:user)) }
  mine = ->(event, user) { CheckDeposit.new(event:, created_by: user) }
  on_the_org = %i[reader member manager parent_reader parent_member parent_manager]
  depositors = %i[member manager parent_manager]
  no_check_deposits = -> { authz_org(plan_type: Event::Plan::SpendOnly) }

  %i[show? index?].each do |rule|
    describe rule.to_s do
      rule_matrix rule, record: theirs, web: on_the_org + %i[auditor admin], v4: on_the_org
    end

    describe "#{rule} with an admin:read token" do
      rule_matrix rule, record: theirs, v4_scopes: "read write admin:read", v4: on_the_org + %i[auditor admin admin_pretending]
    end
  end

  # The page goes with the plan; a deposit already made stays visible.
  describe "index? on a plan without check deposits" do
    rule_matrix :index?, record: theirs, org: no_check_deposits, web: [], v4: []
  end

  describe "show? on a plan without check deposits" do
    rule_matrix :show?, record: theirs, org: no_check_deposits, web: on_the_org + %i[auditor admin], v4: on_the_org
  end

  # A parent org's member isn't a member here; its manager is.
  describe "create?" do
    rule_matrix :create?, record: mine, web: depositors + %i[admin], v4: depositors
  end

  describe "create? with an admin:write token" do
    rule_matrix :create?, record: mine, v4_scopes: "read write admin:write", v4: depositors + %i[admin admin_pretending]
  end

  describe "create? with an admin:read token" do
    rule_matrix :create?, record: mine, v4_scopes: "read write admin:read", v4: depositors
  end

  describe "create? on a demo org" do
    rule_matrix :create?, record: mine, org: -> { authz_org(:demo_mode) }, web: [], v4: []
  end

  describe "create? on a plan without check deposits" do
    rule_matrix :create?, record: mine, org: no_check_deposits, web: [], v4: []
  end

  # The images show the payer's bank account and routing numbers.
  describe "view_image? of someone else's deposit" do
    rule_matrix :view_image?, record: theirs, web: %i[manager parent_manager auditor admin], v4: %i[manager parent_manager]
  end

  describe "view_image? of someone else's deposit with an admin:read token" do
    rule_matrix :view_image?, record: theirs, v4_scopes: "read write admin:read", v4: %i[manager parent_manager auditor admin admin_pretending]
  end

  # Uploading it isn't enough: the uploader must still be on the org.
  describe "view_image? of the persona's own deposit" do
    rule_matrix :view_image?, record: mine, web: on_the_org + %i[auditor admin], v4: on_the_org
  end

  describe "toggle_fronted?" do
    rule_matrix :toggle_fronted?, record: theirs, web: %i[admin], v4: []
  end

  describe "toggle_fronted? with an admin:read token" do
    rule_matrix :toggle_fronted?, record: theirs, v4_scopes: "read write admin:read", v4: []
  end

  describe "toggle_fronted? with an admin:write token" do
    rule_matrix :toggle_fronted?, record: theirs, v4_scopes: "read write admin:write", v4: %i[admin admin_pretending]
  end
end
