# frozen_string_literal: true

require "rails_helper"

RSpec.describe Governance::Admin::Transfer::ApprovalAttempt do
  describe "#denial_summary" do
    it "summarizes an over-limit denial from the snapshotted limit" do
      attempt = described_class.new(
        result: :denied,
        denial_reason: :insufficient_limit,
        current_limit_amount_cents: 1_000_00,
        current_limit_remaining_amount_cents: 50_00
      )

      expect(attempt.denial_summary).to eq("Over limit: $50.00 of $1,000.00 remaining")
    end

    it "summarizes an impersonation denial" do
      attempt = described_class.new(result: :denied, denial_reason: :impersonation)

      expect(attempt.denial_summary).to eq("Attempted during an impersonation session")
    end

    it "returns nil when the attempt wasn't denied" do
      expect(described_class.new(result: :approved).denial_summary).to be_nil
    end
  end

  describe "reporting large approvals" do
    let(:limit) { create(:governance_admin_transfer_limit, amount_cents: 1_000_000_00) }
    let(:transfer) { create(:ach_transfer, event: create(:event, :with_positive_balance)) }

    def approve(amount_cents, transfer: self.transfer)
      GovernanceService::Admin::Transfer::Approval.new(transfer:, amount_cents:, user: limit.user).run
    end

    def large_approval_emails
      ActionMailer::Base.deliveries.select { |mail| mail.subject.start_with?("[HCB] Large Admin Transfer Approved") }
    end

    # Stand-ins for Gary and Mel, whose production accounts the mailer looks up
    before do
      recipients = [create(:user, email: "gary@example.com"), create(:user, email: "mel@example.com")]
      stub_const("Governance::Admin::Transfer::ApprovalAttemptMailer::LARGE_APPROVAL_RECIPIENTS", recipients.map(&:public_id))
    end

    it "emails Gary and Mel about an approval over $250,000" do
      perform_enqueued_jobs { approve(250_000_01) }

      mail = large_approval_emails.sole
      expect(mail.to).to contain_exactly("gary@example.com", "mel@example.com")
      expect(mail.subject).to eq("[HCB] Large Admin Transfer Approved: #{limit.user.name} approved $250,000.01")
      expect(mail.html_part&.decoded || mail.body.decoded).to include("over $250,000.00")
    end

    it "emails about an approval over half of the admin's limit" do
      limit.update!(amount_cents: 10_000_00)

      perform_enqueued_jobs { approve(5_000_01) }

      body = large_approval_emails.sole.then { |mail| mail.html_part&.decoded || mail.body.decoded }
      expect(body).to include("over half of their $10,000.00 limit")
      expect(body).not_to include("over $250,000.00")
    end

    it "doesn't email about an approval of exactly half the limit" do
      limit.update!(amount_cents: 10_000_00)

      perform_enqueued_jobs { approve(5_000_00) }

      expect(large_approval_emails).to be_empty
    end

    it "doesn't email about an approval of exactly $250,000 under half the limit" do
      perform_enqueued_jobs { approve(250_000_00) }

      expect(large_approval_emails).to be_empty
    end

    it "doesn't email about a denied attempt, which is reported separately" do
      limit.update!(amount_cents: 10_000_00)

      perform_enqueued_jobs { approve(10_000_01) }

      expect(large_approval_emails).to be_empty
    end

    it "doesn't email again when the same admin approves the transfer again" do
      perform_enqueued_jobs do
        approve(300_000_00)
        approve(300_000_00)
      end

      expect(large_approval_emails.size).to eq(1)
    end
  end
end
