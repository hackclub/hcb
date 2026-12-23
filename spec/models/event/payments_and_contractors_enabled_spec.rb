# frozen_string_literal: true

require "rails_helper"

RSpec.describe Event, "#payments_and_contractors_enabled?" do
  let(:event) { create(:event) }

  subject { event.payments_and_contractors_enabled? }

  it { is_expected.to eq(false) }

  context "when the org is in the rollout" do
    before { Flipper.enable(:payments_contractors_refresh_2026_06_26, event) }

    it { is_expected.to eq(true) }
  end

  context "when the org has left the rollout" do
    let(:payee) { create(:payee, event:) }

    context "after sending a payment" do
      before { create(:payment, payee:) }

      it { is_expected.to eq(true) }
    end

    context "after hiring a contractor" do
      before { create(:payroll_position, payee:) }

      it { is_expected.to eq(true) }
    end

    context "with only a payee" do
      before { payee }

      it { is_expected.to eq(false) }
    end
  end
end
