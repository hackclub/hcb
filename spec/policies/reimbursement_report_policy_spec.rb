# frozen_string_literal: true

require "rails_helper"

RSpec.describe Authz::Reimbursement::ReportPolicy do
  describe "#payout_methods?" do
    it "permits the report creator and admins" do
      report = create(:reimbursement_report)

      expect(described_class.new(report, user: report.user).apply(:payout_methods?)).to eq(true)
      expect(described_class.new(report, user: create(:user, :make_admin)).apply(:payout_methods?)).to eq(true)
    end

    it "refuses a manager of the organization who isn't the creator" do
      report = create(:reimbursement_report)
      manager = create(:user)
      create(:organizer_position, user: manager, event: report.event, role: :manager)

      expect(described_class.new(report, user: manager).apply(:payout_methods?)).to be_falsey
    end
  end

  describe "#retry?" do
    it "permits an admin" do
      report = create(:reimbursement_report)

      expect(described_class.new(report, user: create(:user, :make_admin)).apply(:retry?)).to eq(true)
    end

    it "refuses the report creator" do
      report = create(:reimbursement_report)

      expect(described_class.new(report, user: report.user).apply(:retry?)).to eq(false)
    end
  end
end
