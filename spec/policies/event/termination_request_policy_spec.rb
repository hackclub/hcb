# frozen_string_literal: true

require "rails_helper"

RSpec.describe Event::TerminationRequestPolicy, type: :policy do
  let(:event) { create(:event) }
  let(:request) { build(:event_termination_request, event:) }

  def policy_for(user)
    described_class.new(request, user:)
  end

  describe "#create?" do
    it "permits a contract signee" do
      signee = create(:user)
      create(:organizer_position, user: signee, event:, role: :manager, is_signee: true)

      expect(policy_for(signee).apply(:create?)).to eq(true)
    end

    it "denies a manager who has not signed the contract" do
      manager = create(:user)
      create(:organizer_position, user: manager, event:, role: :manager)

      expect(policy_for(manager).apply(:create?)).to eq(false)
    end

    it "denies a signee of a different organization" do
      signee = create(:user)
      create(:organizer_position, user: signee, event: create(:event), is_signee: true)

      expect(policy_for(signee).apply(:create?)).to eq(false)
    end

    it "denies admins who are not signees" do
      expect(policy_for(create(:user, :make_admin)).apply(:create?)).to eq(false)
    end

    it "denies signed-out visitors" do
      expect(policy_for(nil).apply(:create?)).to eq(false)
    end
  end

  describe "#withdraw?" do
    let(:signee) { create(:user) }

    before { create(:organizer_position, user: signee, event:, is_signee: true) }

    it "permits any signee of the organization while the request is pending" do
      request = create(:event_termination_request, event:, requested_by: create(:user))

      expect(described_class.new(request, user: signee).apply(:withdraw?)).to eq(true)
    end

    it "denies once the request is no longer pending" do
      request = create(:event_termination_request, event:, requested_by: signee)
      request.withdraw!

      expect(described_class.new(request, user: signee).apply(:withdraw?)).to eq(false)
    end

    it "denies a non-signee member" do
      member = create(:user)
      create(:organizer_position, user: member, event:)
      request = create(:event_termination_request, event:, requested_by: signee)

      expect(described_class.new(request, user: member).apply(:withdraw?)).to eq(false)
    end
  end

  describe "admin actions" do
    it "limits index and show to auditors, and close and reopen to admins" do
      auditor = create(:user, access_level: :auditor)
      admin = create(:user, :make_admin)
      organizer = create(:user)

      expect(policy_for(auditor).apply(:index?)).to eq(true)
      expect(policy_for(auditor).apply(:show?)).to eq(true)
      expect(policy_for(auditor).apply(:close?)).to eq(false)
      expect(policy_for(admin).apply(:close?)).to eq(true)
      expect(policy_for(admin).apply(:reopen?)).to eq(true)
      expect(policy_for(organizer).apply(:index?)).to eq(false)
    end
  end
end
