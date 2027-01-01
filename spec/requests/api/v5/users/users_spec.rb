# frozen_string_literal: true

require "rails_helper"

RSpec.describe "v5 users", type: :request do
  let_it_be(:event) { create(:event, is_public: false) }
  let_it_be(:user) { create(:user, full_name: "Fiona Hackworth", birthday: 17.years.ago.to_date) }
  let_it_be(:teammate) { create(:user, full_name: "Jordan Lee") }
  before_all do
    create(:organizer_position, user:, event:, role: :reader)
    create(:organizer_position, user: teammate, event:, role: :member)
  end

  let(:token) { v5_token(user, scopes: "users:write uploads:write") }
  let(:public_keys) { %i[id object name avatar hcb_staff] }

  def see(target, token: self.token) = v5_request("users.retrieve", path_params: { id: target.public_id }, token:) && response.status
  def find(email, token: self.token) = v5_request("users.list", query: { email: }, token:) && v5_ids

  describe "user.retrieve" do
    v5_role_matrix("user.retrieve", allowed: :anyone, outcomes: { signed_out: :unauthenticated }) { |token, *| v5_request "user.retrieve", token: }

    it "shows the caller all of their own account" do
      v5_request("user.retrieve", token:)
      expect(v5_body).to include(name: "Fiona Hackworth", email: user.email, staff_role: "none", billing_address: nil, card_locking: nil, permissions: { update: true })
      expect(v5_body[:task_summary]).to match(missing_receipt_count: 0, pending_invitation_count: a_kind_of(Integer), reimbursement_draft_count: 0, reimbursement_review_count: 0)
    end

    it "counts only the token's organizations" do
      # Each position's factory leaves an invitation behind
      create(:organizer_position_invite, event: create(:event), user:)
      v5_request("user.retrieve", token:)
      expect(v5_body.dig(:task_summary, :pending_invitation_count)).to eq(2)
      v5_request "user.retrieve", token: v5_token(user, scopes: "users:read", organizations: [event])
      expect(v5_body.dig(:task_summary, :pending_invitation_count)).to eq(1)
    end

    it "says whether cards are locked" do
      Flipper.enable(:card_locking)
      v5_request("user.retrieve", token:)
      expect(v5_body[:card_locking]).to eq(locked: false, overdue_receipt_count: 0)
    end
  end

  describe "user.update" do
    v5_role_matrix("user.update", allowed: :anyone, outcomes: { signed_out: :unauthenticated }) { |token, *| v5_request "user.update", body: { preferred_name: "Fi" }, token: }

    def update(**body) = v5_request("user.update", body:, token:)

    it "changes each setting, and only what it's given" do
      expect { update(full_name: "Fiona Hill", preferred_name: "Fi", birthday: "2007-03-14", seasonal_themes_enabled: false) }.to emit_v5_event("user.updated").for(user)
      expect(v5_body).to include(name: "Fi", full_name: "Fiona Hill", birthday: "2007-03-14", seasonal_themes_enabled: false)

      update(notification_settings: { comment_emails: "none", card_charge_notifications: "none" })
      expect(v5_body[:notification_settings]).to include(comment_emails: "none", card_charge_notifications: "none", monthly_donation_summary: true)
      update(notification_settings: { monthly_donation_summary: false })
      expect(v5_body[:notification_settings]).to include(comment_emails: "none", monthly_donation_summary: false)
      expect { update(preferred_name: "Fi") }.not_to emit_v5_event("user.updated")
    end

    it "refuses what isn't valid or can't change here" do
      update(full_name: "Fiona")
      expect(response).to be_v5_error(422, "validation_failed", param: "full_name")
      update(preferred_name: "😀")
      expect(response).to be_v5_error(422, "validation_failed", param: "preferred_name")
      update(birthday: 10.years.ago.to_date.iso8601)
      expect(response).to be_v5_error(422, "validation_failed", param: "birthday")
      update(email: "new@example.com")
      expect(response).to be_v5_error(400, "invalid_request", param: "email")
      update(birthday: nil)
      expect(response).to be_v5_error(400, "invalid_request", param: "birthday")
      update(billing_address: { city: "Shelburne" })
      expect(response).to be_v5_error(422, "validation_failed", param: "billing_address")
    end

    it "sets, shows and removes the picture" do
      token
      upload = ApiUpload.new(api_authorization: ApiAuthorization.last, user:, filename: "me.png", content_type: "image/png", byte_size: 10, status: :ready)
      upload.file.attach(io: file_fixture("receipt.png").open, filename: "me.png")
      upload.save!
      expect { update(avatar_upload_id: upload.public_id) }.to emit_v5_event("user.updated")
      expect(v5_body[:avatar]).to include(content_type: "image/png")
      update(avatar_upload_id: nil)
      expect(v5_body[:avatar]).to be_nil
    end

    it "changes the billing address of cards" do
      allow(StripeService::Issuing::Cardholder).to receive(:update)
      create(:stripe_cardholder, user:)
      user.reload
      expect { update(billing_address: { line1: "15 Falls Road", city: "Shelburne", state: "VT", postal_code: "05482" }) }.to emit_v5_event("user.updated")
      expect(v5_body[:billing_address]).to include(line1: "15 Falls Road", state: "VT", default: false)
      update(billing_address: { state: "ZZ" })
      expect(response).to be_v5_error(422, "validation_failed", param: "billing_address.state")
      update(billing_address: nil)
      expect(v5_body[:billing_address]).to include(default: true)
    end
  end

  describe "users.retrieve" do
    it "shows teammates a name and a picture, and nothing of anyone else" do
      expect(see(teammate)).to eq(200)
      expect(v5_body.keys).to match_array(public_keys + [:permissions])
      expect(see(create(:user))).to eq(404)
      expect(see(teammate, token: nil)).to eq(404)
      expect(see(user, token: v5_token(create(:user), scopes: "users:read"))).to eq(404)
    end

    it "shows a public organization's team to everyone, unless it's in demo mode" do
      event.update!(is_public: true)
      expect(see(teammate, token: nil)).to eq(200)
      expect(v5_body.keys).to match_array(public_keys)
      event.update!(demo_mode: true)
      expect(see(teammate, token: nil)).to eq(404)
    end

    it "never turns an address into a name" do
      invitee = create(:user)
      create(:organizer_position_invite, event:, user: invitee)
      expect(see(invitee)).to eq(404)
    end

    it "keeps former members visible, and staff to anyone signed in" do
      OrganizerPosition.find_by(user: teammate, event:).destroy!
      expect(see(teammate)).to eq(200)
      staff = create(:user, :make_admin)
      expect(see(staff)).to eq(200)
      expect(v5_body).to include(hcb_staff: true)
      expect(v5_body).not_to include(:staff_role)
      expect(see(staff, token: nil)).to eq(404)
    end

    it "shows nothing made from the address" do
      teammate.update_columns(full_name: nil, preferred_name: nil)
      see(teammate)
      expect(v5_body).to include(name: nil, avatar: nil)
      expect(response.body).not_to include(teammate.email.split("@").first, "gravatar")
    end

    it "takes me" do
      v5_request("users.retrieve", path_params: { id: "me" }, token:)
      expect(v5_body).to include(id: user.public_id, email: user.email)
      v5_request "users.retrieve", path_params: { id: "me" }
      expect(response).to be_v5_error(401, "invalid_auth")
    end

    it "takes as many queries to decide about many as about one" do
      people = create_list(:user, 6).each { |person| create(:organizer_position, user: person, event:) }
      count = lambda do |targets|
        queries = 0
        Current.user_visibility = nil
        ActiveSupport::Notifications.subscribed(->(*) { queries += 1 }, "sql.active_record") { Authz::UserVisibility.preload(targets, viewer: user) }
        queries
      end
      count.call(people.first(1))
      expect(count.call(people)).to eq(count.call(people.first(1)))
    end
  end

  describe "users.list" do
    it "finds the caller and current members of their organizations" do
      expect(find(" #{teammate.email.upcase}")).to eq([teammate.public_id])
      expect(find(user.email)).to eq([user.public_id])
      expect(find(teammate.email, token: v5_token(user, scopes: "users:read", organizations: [create(:event)]))).to eq([])
    end

    it "answers the same for no account, a stranger, an invitee and a former member" do
      invitee = create(:user)
      create(:organizer_position_invite, event:, user: invitee)
      former = create(:user)
      create(:organizer_position, user: former, event:).destroy!

      bodies = ["nobody@example.com", create(:user).email, invitee.email, former.email].map { |email| find(email) && response.body }
      expect(bodies.uniq).to eq([{ data: [], has_more: false, next_cursor: nil }.to_json])
    end

    it "needs a token and a whole address" do
      v5_request "users.list", query: { email: user.email }
      expect(response).to be_v5_error(401, "invalid_auth")
      v5_request("users.list", query: { email: "fiona" }, token:)
      expect(response).to be_v5_error(400, "invalid_request", param: "email")
    end
  end

  describe "the mobile app's own" do
    let(:mobile) { v5_token(user, scopes: "users:read", first_party: true) }

    it "app icons are only for it" do
      v5_request "user.app_icons", token: mobile
      expect(v5_body).to include(object: "app_icons", frc: false)
      next if V5Helpers.mcp?

      v5_request("user.app_icons", token:)
      expect(response).to be_v5_error(403, "not_authorized")
    end

    it "support chat token is signed, short-lived and never kept" do
      v5_request "user.intercom_token", token: mobile
      expect(response).to be_v5_error(503, "service_unavailable")

      allow(Credentials).to receive(:fetch).and_call_original
      allow(Credentials).to receive(:fetch).with(:INTERCOM, :IDENTITY_VERIFICATION_SECRET).and_return("shh")
      v5_request "user.intercom_token", token: mobile, idempotency_key: "a"
      claims, = JWT.decode(v5_body[:token], "shh", true, algorithm: "HS256")
      expect(claims).to include("user_id" => user.public_id)
      expect(response.headers["Cache-Control"]).to include("no-store")
      expect(ApiIdempotencyKey.count).to eq(0)
    end
  end

  it "never runs out of names for settings" do
    expect(User::API_COMMENT_EMAILS.values).to match_array(User.comment_notifications.keys)
    expect(User::API_CHARGE_NOTIFICATIONS.values).to match_array(User.charge_notifications.keys)
  end
end
