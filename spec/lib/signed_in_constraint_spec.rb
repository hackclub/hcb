# frozen_string_literal: true

require "rails_helper"
require "signed_in_constraint"

RSpec.describe SignedInConstraint do
  describe ".matches?" do
    include_context "with stubbed session_token cookie"

    context "when there is no session token cookie" do
      let(:session_token) { nil }

      it "returns false" do
        expect(described_class.matches?(request)).to eq(false)
      end
    end

    context "when the session token does not match any session" do
      let(:session_token) { "no-such-token" }

      it "returns false" do
        expect(described_class.matches?(request)).to eq(false)
      end
    end

    context "when the session belongs to a verified signed-in user" do
      let_it_be(:user) { create(:user) }
      let_it_be(:session) { create(:user_session, verified: true, user:, expiration_at: 7.days.from_now) }
      let(:session_token) { session.session_token }

      it "returns true" do
        expect(described_class.matches?(request)).to eq(true)
      end
    end

    context "when the session is unverified with no user (e.g. referral click)" do
      let_it_be(:session) { create(:user_session, verified: false, user: nil, expiration_at: 7.days.from_now) }
      let(:session_token) { session.session_token }

      it "returns false" do
        expect(described_class.matches?(request)).to eq(false)
      end
    end

    context "when the session belongs to an unverified user" do
      let_it_be(:user) { create(:user, verified: false) }
      let_it_be(:session) { create(:user_session, verified: false, user:, expiration_at: 7.days.from_now) }
      let(:session_token) { session.session_token }

      it "returns false" do
        expect(described_class.matches?(request)).to eq(false)
      end
    end

    context "when the session has expired" do
      let_it_be(:user) { create(:user) }
      let_it_be(:session) { create(:user_session, verified: true, user:, expiration_at: 1.minute.ago) }
      let(:session_token) { session.session_token }

      it "returns false" do
        expect(described_class.matches?(request)).to eq(false)
      end
    end

    context "when the session has been signed out" do
      let_it_be(:user) { create(:user) }
      let!(:session) do
        create(:user_session, verified: true, user:,
                              expiration_at: 1.minute.ago,
                              signed_out_at: 1.minute.ago)
      end
      let(:session_token) { session.session_token }

      it "returns false" do
        expect(described_class.matches?(request)).to eq(false)
      end
    end

    context "when the request's cookie jar can't be decrypted (e.g. a synthetic request built by " \
            "ActionDispatch::Routing::RouteSet#recognize_path, which bypasses the cookies middleware)" do
      let(:request) { instance_double("ActionDispatch::Request") }

      before do
        allow(request).to receive(:cookie_jar).and_raise(NoMethodError, "undefined method 'generate_key' for nil")
      end

      it "returns false instead of raising" do
        expect(described_class.matches?(request)).to eq(false)
      end
    end
  end
end
