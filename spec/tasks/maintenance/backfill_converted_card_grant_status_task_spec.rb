# frozen_string_literal: true

require "rails_helper"

RSpec.describe Maintenance::BackfillConvertedCardGrantStatusTask do
  before do
    allow_any_instance_of(CardGrant).to receive(:transfer_money)
  end

  let(:event) { create(:event) }

  it "collects only canceled grants that have a reimbursement report (including soft-deleted reports)" do
    legacy_converted = create(:card_grant, event:).tap do |grant|
      grant.update_column(:status, CardGrant.statuses[:canceled])
      create(:reimbursement_report, event:, user: grant.user, card_grant: grant)
    end
    legacy_converted_deleted_report = create(:card_grant, event:).tap do |grant|
      grant.update_column(:status, CardGrant.statuses[:canceled])
      create(:reimbursement_report, event:, user: grant.user, card_grant: grant).destroy!
    end
    plain_canceled = create(:card_grant, event:).tap do |grant|
      grant.update_column(:status, CardGrant.statuses[:canceled])
    end
    already_converted = create(:card_grant, event:).tap do |grant|
      grant.update_column(:status, CardGrant.statuses[:converted_to_reimbursement])
      create(:reimbursement_report, event:, user: grant.user, card_grant: grant)
    end
    active_grant = create(:card_grant, event:)

    expect(described_class.collection).to contain_exactly(legacy_converted, legacy_converted_deleted_report)
    expect(described_class.collection).not_to include(plain_canceled, already_converted, active_grant)
  end

  it "updates a collected grant to converted_to_reimbursement" do
    grant = create(:card_grant, event:)
    grant.update_column(:status, CardGrant.statuses[:canceled])
    create(:reimbursement_report, event:, user: grant.user, card_grant: grant)

    described_class.process(grant)

    expect(grant.reload).to be_converted_to_reimbursement
  end
end
