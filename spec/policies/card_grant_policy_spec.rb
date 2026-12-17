# frozen_string_literal: true

require "rails_helper"

RSpec.describe CardGrantPolicy, type: :policy do
  before do
    allow_any_instance_of(CardGrant).to receive(:transfer_money)
  end

  describe "#accept_as_reimbursement?" do
    let(:event) { create(:event) }

    it "permits the cardholder when reimbursement conversions are enabled" do
      create(:card_grant_setting, event:, reimbursement_conversions_enabled: true)
      card_grant = create(:card_grant, :pending_invite, event:)
      policy = described_class.new(card_grant, user: card_grant.user)

      expect(policy.apply(:accept_as_reimbursement?)).to be(true)
    end

    it "denies the cardholder when reimbursement conversions are disabled" do
      create(:card_grant_setting, event:, reimbursement_conversions_enabled: false)
      card_grant = create(:card_grant, :pending_invite, event:)
      policy = described_class.new(card_grant, user: card_grant.user)

      expect(policy.apply(:accept_as_reimbursement?)).to be(false)
    end

    it "denies an unrelated user" do
      card_grant = create(:card_grant, :pending_invite, event:)
      policy = described_class.new(card_grant, user: create(:user))

      expect(policy.apply(:accept_as_reimbursement?)).to be(false)
    end

    it "denies once the grant is no longer active" do
      card_grant = create(:card_grant, :pending_invite, event:)
      card_grant.update_column(:status, :canceled)
      policy = described_class.new(card_grant, user: card_grant.user)

      expect(policy.apply(:accept_as_reimbursement?)).to be(false)
    end

    it "denies once a virtual card has been activated" do
      # That's a conversion, gated by `#convert_to_reimbursement_report?`.
      card_grant = create(:card_grant, event:)
      policy = described_class.new(card_grant, user: card_grant.user)

      expect(card_grant.stripe_card).to be_present
      expect(policy.apply(:accept_as_reimbursement?)).to be(false)
    end

    it "denies the cardholder while pre-authorization is outstanding" do
      card_grant = create(:card_grant, :pending_invite, event:, pre_authorization_required: true)
      policy = described_class.new(card_grant, user: card_grant.user)

      expect(card_grant.pre_authorization).to be_draft
      expect(policy.apply(:accept_as_reimbursement?)).to be(false)
    end

    it "permits the cardholder once pre-authorization is approved" do
      card_grant = create(:card_grant, :pending_invite, event:, pre_authorization_required: true)
      card_grant.pre_authorization.update_column(:aasm_state, "approved")
      policy = described_class.new(card_grant.reload, user: card_grant.user)

      expect(policy.apply(:accept_as_reimbursement?)).to be(true)
    end
  end

  describe "#convert_to_reimbursement_report?" do
    let(:event) { create(:event) }

    it "denies the cardholder on a pending grant so acceptance goes through #accept_as_reimbursement" do
      card_grant = create(:card_grant, :pending_invite, event:)
      policy = described_class.new(card_grant, user: card_grant.user)

      expect(policy.apply(:convert_to_reimbursement_report?)).to be(false)
    end

    it "permits the cardholder once a virtual card has been activated" do
      card_grant = create(:card_grant, event:)
      policy = described_class.new(card_grant, user: card_grant.user)

      expect(policy.apply(:convert_to_reimbursement_report?)).to be(true)
    end

    it "denies the cardholder when reimbursement conversions are disabled" do
      create(:card_grant_setting, event:, reimbursement_conversions_enabled: false)
      card_grant = create(:card_grant, event:)
      policy = described_class.new(card_grant, user: card_grant.user)

      expect(policy.apply(:convert_to_reimbursement_report?)).to be(false)
    end

    it "permits a manager on a pending grant" do
      manager = create(:user)
      create(:organizer_position, user: manager, event:, role: :manager)
      card_grant = create(:card_grant, :pending_invite, event:)
      policy = described_class.new(card_grant, user: manager)

      expect(policy.apply(:convert_to_reimbursement_report?)).to be(true)
    end
  end
end
