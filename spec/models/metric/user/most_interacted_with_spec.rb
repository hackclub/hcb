# frozen_string_literal: true

require "rails_helper"

RSpec.describe Metric::User::MostInteractedWith do
  it "counts comments on a transaction the user requested, whether on its HCB code or its ledger item" do
    requester = create(:user)
    commenter = create(:user)
    disbursement = create(:disbursement, requested_by: requester)
    hcb_code = disbursement.outgoing_disbursement.local_hcb_code
    hcb_code.update!(ledger_item: create(:ledger_item))
    create(:comment, commentable: hcb_code, user: commenter, created_at: Date.new(Metric.year, 6, 1))
    create(:comment, commentable: hcb_code.ledger_item, user: commenter, created_at: Date.new(Metric.year, 6, 2))

    expect(described_class.new(subject: requester).calculate).to eq(name: commenter.name, id: commenter.id, comments: 2)
  end

  it "leaves out admin-only and deleted comments" do
    requester = create(:user)
    commenter = create(:user)
    auditor = create(:user, :make_auditor)
    hcb_code = create(:disbursement, requested_by: requester).outgoing_disbursement.local_hcb_code
    created_at = Date.new(Metric.year, 6, 1)
    create(:comment, commentable: hcb_code, user: commenter, created_at:)
    create(:comment, commentable: hcb_code, user: commenter, created_at:).destroy!
    2.times { create(:comment, commentable: hcb_code, user: auditor, admin_only: true, created_at:) }

    expect(described_class.new(subject: requester).calculate).to eq(name: commenter.name, id: commenter.id, comments: 1)
  end

  # Metrics are recalculated after the year ends, when there are newer comments.
  it "only counts comments from Metric.year" do
    requester = create(:user)
    commenter = create(:user)
    hcb_code = create(:disbursement, requested_by: requester).outgoing_disbursement.local_hcb_code
    [
      Time.utc(Metric.year - 1, 12, 31, 23, 59), Time.utc(Metric.year, 1, 1),
      Time.utc(Metric.year, 12, 31, 23, 59), Time.utc(Metric.year + 1, 1, 1)
    ].each { |created_at| create(:comment, commentable: hcb_code, user: commenter, created_at:) }

    expect(described_class.new(subject: requester).calculate).to eq(name: commenter.name, id: commenter.id, comments: 2)
  end
end
