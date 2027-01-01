# frozen_string_literal: true

require "rails_helper"

RSpec.describe OrganizerPosition::Spending::Control, type: :model do
  describe "#deactivate" do
    let(:control) { described_class.create!(organizer_position: create(:organizer_position, role: :member)) }

    it "keeps a control with no allowances" do
      control.deactivate

      expect(control.reload).to have_attributes(active: false, ended_at: be_present)
    end

    it "keeps a control with allowances" do
      control.allowances.create!(authorized_by: create(:user), amount_cents: 10_00, memo: "Snacks")

      control.deactivate

      expect(control.reload).to have_attributes(active: false, ended_at: be_present)
    end
  end
end
