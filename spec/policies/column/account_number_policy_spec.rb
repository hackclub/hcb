# frozen_string_literal: true

require "rails_helper"

RSpec.describe Column::AccountNumberPolicy, type: :policy do
  describe "#create?" do
    let_it_be(:event) { create(:event) }
    let_it_be(:user) { create(:user) }

    subject { described_class.new(event.build_column_account_number, user: user).apply(:create?) }

    context "as a manager" do
      before { create(:organizer_position, user:, event:, role: :manager) }

      it "is allowed" do
        is_expected.to eq(true)
      end
    end

    context "as an auditor" do
      let(:user) { create(:user, :make_auditor) }

      it "is allowed" do
        is_expected.to eq(true)
      end
    end
  end
end
