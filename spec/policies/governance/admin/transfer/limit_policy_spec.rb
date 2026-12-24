# frozen_string_literal: true

require "rails_helper"

RSpec.describe Governance::Admin::Transfer::LimitPolicy, type: :policy do
  describe "#update?" do
    let_it_be(:limit) { create(:governance_admin_transfer_limit) }

    subject { described_class.new(limit, user:, user_session:).apply(:update?) }

    context "as a superadmin" do
      let_it_be(:user) { create(:user, access_level: :superadmin) }
      let_it_be(:user_session) { create(:user_session, user:) }

      it "is allowed" do
        is_expected.to eq(true)
      end
    end

    context "as an admin impersonating a superadmin" do
      let_it_be(:user) { create(:user, access_level: :superadmin) }
      let_it_be(:user_session) { create(:user_session, user:, impersonated_by: create(:user, :make_admin)) }

      it "is denied" do
        is_expected.to eq(false)
      end
    end

    context "as a superadmin with no session, as in v4" do
      let_it_be(:user) { create(:user, access_level: :superadmin) }
      let(:user_session) { nil }

      it "is denied" do
        is_expected.to eq(false)
      end
    end

    context "as an admin" do
      let_it_be(:user) { create(:user, :make_admin) }
      let_it_be(:user_session) { create(:user_session, user:) }

      it "is denied" do
        is_expected.to eq(false)
      end
    end
  end
end
