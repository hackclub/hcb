# frozen_string_literal: true

require "rails_helper"

# Who may do what with a donation, on the web and in v4, including one whose
# org is gone. Event is soft-deleted, so `donation.event` is nil afterwards
# and only staff get through.
RSpec.describe DonationPolicy, type: :policy do
  donation = ->(event) { Donation.new(event:) }
  on_deleted_org = lambda do |event|
    event.destroy!
    Donation.new(event_id: event.id)
  end
  on_the_org = %i[reader member manager parent_reader parent_member parent_manager]
  managers = %i[manager parent_manager]

  it "builds a donation with no org" do
    built = on_deleted_org.call(authz_org)

    expect(built.event_id).to be_present
    expect(built.event).to be_nil
  end

  describe "show?" do
    rule_matrix :show?, record: donation, web: on_the_org + %i[auditor admin], v4: on_the_org
  end

  describe "create?" do
    rule_matrix :create?, record: donation, web: %i[member manager parent_manager admin], v4: %i[member manager parent_manager]
  end

  describe "update?" do
    rule_matrix :update?, record: donation, web: managers + %i[admin], v4: managers
  end

  describe "update_email?" do
    rule_matrix :update_email?, record: donation, web: %i[admin], v4: []
  end

  describe "on a deleted org" do
    describe "show?" do
      rule_matrix :show?, record: on_deleted_org, web: %i[auditor admin], v4: []
    end

    describe "show? with an admin:read token" do
      rule_matrix :show?, record: on_deleted_org, v4_scopes: "read write admin:read", v4: %i[auditor admin admin_pretending]
    end

    describe "create?" do
      rule_matrix :create?, record: on_deleted_org, web: %i[admin], v4: []
    end

    describe "update?" do
      rule_matrix :update?, record: on_deleted_org, web: %i[admin], v4: []
    end

    describe "update? with an admin:write token" do
      rule_matrix :update?, record: on_deleted_org, v4_scopes: "read write admin:write", v4: %i[admin admin_pretending]
    end

    describe "update_email?" do
      rule_matrix :update_email?, record: on_deleted_org, web: %i[admin], v4: []
    end
  end
end
