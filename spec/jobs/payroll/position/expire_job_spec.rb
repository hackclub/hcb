# frozen_string_literal: true

require "rails_helper"

RSpec.describe Payroll::Position::ExpireJob, type: :job do
  let(:position) { create(:payroll_position, aasm_state: :onboarded) }

  around do |example|
    PublicActivity.with_tracking { example.run }
  end

  it "expires an onboarded position and logs it with no owner" do
    described_class.perform_now(position)

    expect(position.reload).to be_expired
    expect(PublicActivity::Activity.where(trackable: position).where.not(key: "payroll_position.create").sole)
      .to have_attributes(key: "payroll_position.expired", owner: nil, event_id: position.event.id)
  end

  it "leaves a position that never finished onboarding alone" do
    position.update!(aasm_state: :onboarding)

    described_class.perform_now(position)

    expect(position.reload).to be_onboarding
    expect(PublicActivity::Activity.where(trackable: position).where.not(key: "payroll_position.create")).to be_empty
  end
end
