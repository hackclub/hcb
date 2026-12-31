# frozen_string_literal: true

require "rails_helper"

RSpec.describe Event, "#contractors_enabled?" do
  let(:event) { create(:event) }

  subject { event.contractors_enabled? }

  it { is_expected.to eq(false) }

  context "with only the payments flag" do
    before { Flipper.enable(:payments_contractors_refresh_2026_06_26, event) }

    it { is_expected.to eq(false) }
  end

  context "with only the contractors flag" do
    before { Flipper.enable(:contractors_2026_12_29, event) }

    it { is_expected.to eq(false) }
  end

  context "with both flags" do
    before do
      Flipper.enable(:payments_contractors_refresh_2026_06_26, event)
      Flipper.enable(:contractors_2026_12_29, event)
    end

    it { is_expected.to eq(true) }
  end

  context "without either flag" do
    let(:payee) { create(:payee, event:) }

    it "stays on for an org that has hired a contractor" do
      create(:payroll_position, payee:)

      expect(event.contractors_enabled?).to eq(true)
    end

    it "stays off for an org that has only sent a payment" do
      create(:payment, payee:)

      expect(event.contractors_enabled?).to eq(false)
    end
  end
end
