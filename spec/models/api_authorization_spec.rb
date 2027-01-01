# frozen_string_literal: true

require "rails_helper"

RSpec.describe ApiAuthorization do
  let_it_be(:user) { create(:user) }

  def problems(*, **)
    build(:api_authorization, *, user:, **).tap(&:validate).errors.attribute_names
  end

  describe "validation" do
    it "accepts an ordinary approval and personal access token" do
      expect(problems(payment_limit_cents: 100_00)).to be_empty
      expect(problems(:personal_access_token, scopes: "tags:read payment_details:read")).to be_empty
    end

    it "only takes scopes HCB has" do
      expect(problems(scopes: "")).to eq([:scopes])
      expect(problems(:personal_access_token, scopes: "tags:read read")).to eq([:scopes])
      expect(problems(:personal_access_token, scopes: "admin:read")).to eq([:scopes])
    end

    it "needs a name and an expiry within 366 days for a personal access token, which can't be for AI" do
      expect(problems(:personal_access_token, name: " ")).to eq([:name])
      expect(problems(:personal_access_token, expires_at: nil)).to eq([:expires_at])
      expect(problems(:personal_access_token, expires_at: 1.minute.ago)).to eq([:expires_at])
      expect(problems(:personal_access_token, expires_at: 366.days.from_now)).to be_empty
      expect(problems(:personal_access_token, expires_at: 367.days.from_now)).to eq([:expires_at])
      expect(problems(:personal_access_token, scopes: "tags:read mcp")).to eq([:scopes])
    end

    it "gives an application only what it's registered for" do
      application = create(:oauth_application, :v5, scopes: "tags:read payment_details:read", trusted: false)

      expect(problems(application:)).to be_empty
      expect(problems(application:, scopes: "tags:write")).to eq([:scopes])
      expect(problems(application:, scopes: "payment_details:read")).to eq([:scopes])
      expect(problems(application: create(:oauth_application, :v5), scopes: "payment_details:read")).to be_empty
      expect(problems(application: create(:oauth_application, :v5), scopes: "tags:read mcp")).to eq([:scopes])
    end

    it "needs an application that uses v5" do
      expect(problems(application: create(:oauth_application, :v5, api_version: 4))).to eq([:application])
    end

    it "doesn't limit payments in HCB's own apps" do
      application = create(:oauth_application, :v5, first_party: true)

      expect(problems(application:)).to be_empty
      expect(problems(application:, payment_limit_cents: 1)).to eq([:payment_limit_cents])
      expect(problems(payment_limit_cents: 0)).to eq([:payment_limit_cents])
    end

    describe "for an AI app" do
      let(:application) do
        allow(User).to receive(:system_user).and_return(user)
        McpService::OauthApplication.find_or_create!
      end

      it "is allowed while the flag is on for the user" do
        expect(problems(application:, scopes: "tags:read mcp")).to eq([:application])
        Flipper.enable(:mcp_v5_2026, user)
        expect(problems(application:, scopes: "tags:read mcp")).to be_empty
      end

      it "says it's for AI, never has bank details, and lasts 90 days" do
        Flipper.enable(:mcp_v5_2026)
        expect(problems(application:, scopes: "tags:read")).to eq([:scopes])
        expect(problems(application:, scopes: "payment_details:read mcp")).to eq([:scopes])

        freeze_time
        expect(create(:api_authorization, user:, application:, scopes: "tags:read mcp", expires_at: 1.year.from_now).expires_at).to eq(90.days.from_now)
      end
    end

    it "is limited to organizations the user can see" do
      own = create(:event, is_public: false)
      create(:organizer_position, user:, event: own)
      other = create(:event, is_public: false)

      expect(problems(all_organizations: false)).to eq([:organizations])
      expect(problems(all_organizations: false, organizations: [own])).to be_empty
      expect(problems(all_organizations: false, organizations: [own, other])).to eq([:organizations])
      expect(problems(organizations: [own])).to eq([:organizations])
    end
  end

  it "allows the chosen organizations and everything below them, also what's made later" do
    organization = create(:event)
    child = create(:event, parent: organization)
    create(:organizer_position, user:, event: organization)
    limited = create(:api_authorization, user:, all_organizations: false, organizations: [organization])
    later = create(:event, parent: child)

    expect(described_class.find(limited.id).allowed_event_ids).to contain_exactly(organization.id, child.id, later.id)
    expect(create(:api_authorization, user:).allowed_event_ids).to be_nil
  end

  it "stops working when it's revoked, expires, or its user is locked" do
    authorization = create(:api_authorization, :personal_access_token)
    expect(authorization).to be_active
    expect(described_class.active).to include(authorization)

    travel_to(31.days.from_now) do
      expect(authorization).not_to be_active
      expect(described_class.active).not_to include(authorization)
    end
    authorization.user.update!(locked_at: Time.current)
    expect(authorization).not_to be_active
  end

  it "ends for good when its user is locked" do
    authorization = create(:api_authorization, user: create(:user))
    authorization.user.lock!
    authorization.user.unlock!

    expect(authorization.reload).to be_revoked
  end

  describe "#revoke!" do
    it "ends its tokens and everything not exchanged yet, and logs it once" do
      authorization = create(:api_authorization, user:)
      application = authorization.application
      token = create(:api_token, user:, api_authorization: authorization, application:)
      other = create(:api_token, user:, application:)
      grant = Doorkeeper::AccessGrant.create!(application:, resource_owner_id: user.id, redirect_uri: application.redirect_uri, expires_in: 300, api_authorization: authorization)
      Doorkeeper::DeviceAuthorizationGrant::DeviceGrant.create!(application:, resource_owner_id: user.id, expires_in: 300, api_authorization: authorization)

      PublicActivity.with_tracking { 2.times { authorization.revoke! } }

      expect(authorization.reload).to be_revoked
      expect([token.reload, grant.reload]).to all(be_revoked)
      expect(authorization.device_grants).to be_empty
      expect(other.reload).not_to be_revoked
      expect(PublicActivity::Activity.where(trackable: authorization).sole).to have_attributes(key: "api_authorization.revoked", owner: user, parameters: { "application_name" => "Budget Buddy" })
    end
  end

  it "keeps its application from being deleted" do
    application = create(:api_authorization).application

    expect(application.destroy).to be(false)
  end
end
