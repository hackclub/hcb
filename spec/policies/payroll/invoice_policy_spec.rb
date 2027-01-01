# frozen_string_literal: true

require "rails_helper"

RSpec.describe Payroll::InvoicePolicy, type: :policy do
  let_it_be(:organizer) { create(:user) }
  let_it_be(:event) { create(:event, organizers: [organizer]) }
  let_it_be(:legal_entity) { create(:legal_entity) }
  let_it_be(:payee) { create(:payee, event:, legal_entity:) }
  let_it_be(:position) { create(:payroll_position, payee:, aasm_state: :onboarded) }
  let(:invoice) { position.invoices.build }

  before do
    Flipper.enable(:payments_contractors_refresh_2026_06_26, event)
    Flipper.enable(:contractors_2026_12_29, event)
    allow(User).to receive(:system_user).and_return(create(:user, email: User::SYSTEM_USER_EMAIL))
  end

  describe "#on_behalf?" do
    it "is allowed for an organizer who can review the position" do
      expect(described_class.new(invoice, user: organizer).apply(:on_behalf?)).to eq(true)
    end

    it "is denied for the contractor themselves, even when they can review the position" do
      create(:legal_entity_user, legal_entity:, user: organizer)

      policy = described_class.new(invoice, user: organizer)
      expect(policy.apply(:on_behalf?)).to eq(false)
      expect(policy.apply(:create?)).to eq(true)
    end

    it "is denied for a user with no permissions on the event" do
      expect(described_class.new(invoice, user: create(:user)).apply(:on_behalf?)).to eq(false)
    end

    it "is denied before the position has finished onboarding" do
      position.update_column(:aasm_state, "onboarding")

      policy = described_class.new(invoice, user: organizer)
      expect(policy.apply(:on_behalf?)).to eq(false)
      expect(policy.apply(:new?)).to eq(false)
      expect(policy.apply(:create?)).to eq(false)
    end
  end

  describe "after the position expires" do
    before do
      create(:legal_entity_user, legal_entity:, user: contractor)
      position.update_columns(aasm_state: "expired", start_date: 60.days.ago.to_date, end_date: 10.days.ago.to_date)
    end

    let(:contractor) { create(:user) }

    it "lets the contractor submit a final invoice during the grace period" do
      expect(described_class.new(invoice, user: contractor).apply(:create?)).to eq(true)
    end

    it "denies the contractor once the grace period is over" do
      position.update_columns(start_date: 90.days.ago.to_date, end_date: 31.days.ago.to_date)

      expect(described_class.new(invoice, user: contractor).apply(:create?)).to eq(false)
    end
  end

  describe "#approve?" do
    it "is denied when the org is financially frozen" do
      event.update!(financially_frozen: true)

      policy = described_class.new(invoice, user: organizer)
      expect(policy.apply(:approve?)).to eq(false)
      expect(policy.apply(:reject?)).to eq(false)
    end

    it "is denied for the contractor themselves, even after the position ends" do
      create(:legal_entity_user, legal_entity:, user: organizer)
      position.update_column(:aasm_state, "terminated")

      policy = described_class.new(invoice, user: organizer)
      expect(policy.apply(:approve?)).to eq(false)
      expect(policy.apply(:reject?)).to eq(false)
    end

    it "is denied for the person the payee was invited as, even before they join its legal entity" do
      organizer.update!(email: payee.email)

      policy = described_class.new(invoice, user: organizer)
      expect(policy.apply(:approve?)).to eq(false)
      expect(policy.apply(:reject?)).to eq(false)
      expect(policy.apply(:on_behalf?)).to eq(false)
    end
  end

  describe "#show?" do
    def role_on_event(role)
      create(:user).tap { |user| create(:organizer_position, user:, event:, role:) }
    end

    it "is allowed for anyone who can see the contractor's page" do
      [organizer, role_on_event(:reader), role_on_event(:member), create(:user, access_level: :auditor), create(:user, access_level: :admin)].each do |user|
        expect(described_class.new(invoice, user: user).apply(:show?)).to eq(true), "expected #{user.access_level} user to see the invoice"
      end
    end

    it "is denied for outsiders, signed-out visitors, and contractors outside the organization" do
      contractor = create(:user)
      create(:legal_entity_user, legal_entity:, user: contractor)

      [create(:user), nil, contractor].each do |user|
        expect(described_class.new(invoice, user: user).apply(:show?)).to eq(false)
      end
    end
  end

  describe "#cancel?" do
    it "is allowed for the contractor, even after the position ends" do
      create(:legal_entity_user, legal_entity:, user: contractor = create(:user))
      position.update_column(:aasm_state, "terminated")

      expect(described_class.new(invoice, user: contractor).apply(:cancel?)).to eq(true)
    end

    it "is denied for an organizer who can review the position" do
      expect(described_class.new(invoice, user: organizer).apply(:cancel?)).to eq(false)
    end

    it "is denied for a user with no relation to the position" do
      expect(described_class.new(invoice, user: create(:user)).apply(:cancel?)).to eq(false)
    end
  end

  # Asked by ReceiptablePolicy, which lets the organization's own members upload.
  describe "#receiptable_upload?" do
    it "is allowed for the contractor, who isn't a member of the organization" do
      contractor = create(:user)
      create(:legal_entity_user, legal_entity:, user: contractor)

      expect(described_class.new(invoice, user: contractor).apply(:receiptable_upload?)).to eq(true)
    end

    it "is denied for everyone else, signed in or not" do
      [organizer, create(:user), nil].each do |user|
        expect(described_class.new(invoice, user:).apply(:receiptable_upload?)).to eq(false)
      end
    end
  end
end
