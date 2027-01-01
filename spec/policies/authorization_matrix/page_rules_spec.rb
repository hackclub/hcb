# frozen_string_literal: true

require "rails_helper"

# The rules the website's own pages ask, next to the show? of the same policy:
# both must keep today's answers.
org_team = %i[reader member manager parent_reader parent_member parent_manager]

RSpec.describe GSuitePolicy, type: :policy do
  %i[show? view_page?].each do |rule|
    describe rule.to_s do
      rule_matrix rule, record: ->(event) { GSuite.new(event:) }, web: org_team + %i[auditor admin]
    end

    describe "#{rule} once the workspace is being revoked" do
      rule_matrix rule, record: ->(event) { GSuite.new(event:, revocation: GSuite::Revocation.new) }, web: %i[auditor admin]
    end
  end
end

RSpec.describe Payroll::PositionPolicy, type: :policy do
  position = ->(event) { create(:payroll_position, payee: create(:payee, event:)) }

  before do
    allow(User).to receive(:system_user).and_return(create(:user, email: User::SYSTEM_USER_EMAIL))
    %i[payments_contractors_refresh_2026_06_26 contractors_2026_12_29].each { Flipper.enable(it) }
  end

  %i[show? view_details?].each do |rule|
    describe rule.to_s do
      rule_matrix rule, record: position, web: org_team + %i[auditor admin]
    end
  end
end

RSpec.describe Payroll::InvoicePolicy, type: :policy do
  before do
    allow(User).to receive(:system_user).and_return(create(:user, email: User::SYSTEM_USER_EMAIL))
    %i[payments_contractors_refresh_2026_06_26 contractors_2026_12_29].each { Flipper.enable(it) }
  end

  %i[show? view_review?].each do |rule|
    describe rule.to_s do
      rule_matrix rule, record: ->(event) { create(:payroll_position, payee: create(:payee, event:)).invoices.build }, web: org_team + %i[auditor admin]
    end

    # The contractor sees their invoices from My Pay, never on this page.
    describe "#{rule} for the contractor" do
      rule_matrix rule, web: [], personas: %i[outsider], record: lambda { |event, user|
        legal_entity = create(:legal_entity)
        create(:legal_entity_user, legal_entity:, user:)
        create(:payroll_position, payee: create(:payee, event:, legal_entity:)).invoices.build
      }
    end
  end
end

RSpec.describe RecurringDonationPolicy, type: :policy do
  %i[show? donor_link? pay? finished?].each do |rule|
    describe rule.to_s do
      rule_matrix rule, record: ->(event) { RecurringDonation.new(event:) }, web: AuthorizationMatrix::PERSONAS
    end
  end
end
