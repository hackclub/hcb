# frozen_string_literal: true

require "rails_helper"

RSpec.describe SessionsHelper, type: :helper do
  describe "#sign_in" do
    it "remembers the browser after signing out" do
      helper.sign_in(user: create(:user))
      expect(helper.cookies[:hcb_signed_in_before]).to eq("1")

      helper.sign_out
      expect(helper.cookies[:session_token]).to be_nil
      expect(helper.cookies[:hcb_signed_in_before]).to eq("1")
    end

    it "does not remember an impersonated login" do
      allow(helper).to receive(:current_user).and_return(create(:user, :make_admin))
      helper.sign_in(user: create(:user), impersonate: true)

      expect(helper.cookies[:hcb_signed_in_before]).to be_nil
    end

    it "does not remember anonymous or unverified sessions" do
      helper.create_session
      expect(helper.cookies[:hcb_signed_in_before]).to be_nil

      helper.create_session(user: create(:user, verified: false))
      expect(helper.cookies[:hcb_signed_in_before]).to be_nil
    end
  end

  describe "#restricted_detail_label" do
    it "asks logged-out visitors to sign in" do
      allow(helper).to receive(:signed_in?).and_return(false)
      expect(helper.restricted_detail_label).to eq("Sign in to view")
    end

    it "tells signed-in non-members the detail is for members" do
      allow(helper).to receive(:signed_in?).and_return(true)
      expect(helper.restricted_detail_label).to eq("Members only")
    end
  end
end
