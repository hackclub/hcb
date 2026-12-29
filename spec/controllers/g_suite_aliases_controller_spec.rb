# frozen_string_literal: true

require "rails_helper"

RSpec.describe GSuiteAliasesController do
  include SessionSupport

  let(:g_suite) { create(:g_suite, domain: "event.example.com") }
  let(:g_suite_account) { create(:g_suite_account, g_suite:) }

  before do
    allow_any_instance_of(Partners::Google::GSuite::CreateUserAlias).to receive(:run).and_return(true)
    allow_any_instance_of(Partners::Google::GSuite::DeleteUserAlias).to receive(:run).and_return(true)
    create_session(g_suite.event.users.first, verified: true)
  end

  def create_alias(address)
    post(:create, params: { g_suite_account_id: g_suite_account.id, address: })
  end

  describe "#create" do
    it "creates an alias on the Google Workspace's domain" do
      create_alias("Jane.Doe")

      expect(flash[:success]).to eq("Google Workspace alias created.")
      expect(g_suite_account.g_suite_aliases.pluck(:address)).to eq(["Jane.Doe@event.example.com"])
    end

    it "ignores whitespace around the username" do
      create_alias(" jane ")

      expect(g_suite_account.g_suite_aliases.pluck(:address)).to eq(["jane@event.example.com"])
    end

    it "shows an error, without calling Google, for a username with another domain in it" do
      expect_any_instance_of(Partners::Google::GSuite::CreateUserAlias).not_to receive(:run)

      expect { create_alias("ceo@other.example.com") }.not_to change(GSuiteAlias, :count)

      expect(flash[:error]).to start_with("Address can only have letters, numbers,")
      expect(response).to redirect_to(event_g_suite_overview_path(event_id: g_suite.event.slug))
    end
  end

  context "once the Google Workspace is revoked" do
    before { GSuite::Revocation.create!(g_suite:, reason: :invalid_dns).mark_revoked! }

    it "doesn't let a manager create an alias" do
      expect { create_alias("jane") }.not_to change(GSuiteAlias, :count)

      expect(flash[:error]).to eq("You are not authorized to perform this action.")
    end

    it "doesn't let a manager delete an alias" do
      g_suite_alias = create(:g_suite_alias, g_suite_account:)

      delete(:destroy, params: { id: g_suite_alias.id })

      expect(flash[:error]).to eq("You are not authorized to perform this action.")
      expect(GSuiteAlias.exists?(g_suite_alias.id)).to be(true)
    end
  end
end
