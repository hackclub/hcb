# frozen_string_literal: true

require "rails_helper"

RSpec.describe Api::V4::CardGrantsController do
  render_views

  describe "#create" do
    def card_grant_params
      {
        amount_cents: "123_45",
        email: "recipient@example.com",
        keyword_lock: "some keywords",
        purpose: "Raffle prize",
        one_time_use: "true",
        pre_authorization_required: "true",
        instructions: "Here's a card grant for your raffle prize"
      }
    end

    it "creates a card grant" do
      user = create(:user, full_name: "Orpheus the Dinosaur", email: "orpheus@hackclub.com")
      event = create(:event, :with_positive_balance, name: "Test Event", plan_type: Event::Plan::HackClubAffiliate)
      create(:card_grant_setting, event:)
      create(:organizer_position, user:, event:)

      token = create(:api_token, user:)
      request.headers["Authorization"] = "Bearer #{token.plaintext_token}"

      # `UsersHelper#profile_picture_for` uses `gravatar_url` if the user
      # hasn't uploaded an image. The background colour for the Gravatar
      # fallback image is determined by the user's ID, which makes the
      # response value unpredictable.
      allow_any_instance_of(UsersHelper).to receive(:gravatar_url).and_return("https://gravatar.com/avatar/stubbed")

      post(:create, params: { event_id: event.friendly_id, **card_grant_params, expand: "disbursements,user,organization" }, as: :json)

      expect(response).to have_http_status(:created)
      card_grant = event.card_grants.sole
      disbursement = card_grant.disbursement
      recipient = card_grant.user

      serialized_event = {
        "id"                                => event.public_id,
        "object"                            => "organization",
        "parent_id"                         => nil,
        "name"                              => "Test Event",
        "slug"                              => "test-event",
        "background_image"                  => nil,
        "country"                           => nil,
        "fee_percentage"                    => 0.0,
        "financially_frozen"                => false,
        "icon"                              => nil,
        "donation_page_available"           => true,
        "playground_mode"                   => false,
        "playground_mode_meeting_requested" => nil,
        "transparent"                       => true,
        "created_at"                        => event.created_at.iso8601(3)
      }

      expect(response.parsed_body).to eq(
        {
          "id"                         => card_grant.public_id,
          "object"                     => "card_grant",
          "amount_cents"               => 123_45,
          "card_id"                    => nil,
          "one_time_use"               => true,
          "pre_authorization_required" => true,
          "status"                     => "active",
          "allowed_categories"         => [],
          "allowed_merchants"          => [],
          "category_lock"              => [],
          "merchant_lock"              => [],
          "purpose"                    => "Raffle prize",
          "keyword_lock"               => "some keywords",
          "email"                      => "recipient@example.com",
          "expires_on"                 => card_grant.expiration_at.iso8601,
          "disbursements"              => [
            {
              "id"                      => disbursement.public_id,
              "object"                  => "disbursement",
              "memo"                    => "Grant to recipient",
              "reason"                  => disbursement.name,
              "status"                  => "completed",
              "transaction_id"          => disbursement.local_hcb_code.public_id,
              "outgoing_transaction_id" => disbursement.outgoing_disbursement.local_hcb_code.public_id,
              "incoming_transaction_id" => disbursement.incoming_disbursement.local_hcb_code.public_id,
              "amount_cents"            => 123_45,
              "card_grant_id"           => card_grant.public_id,
              "from"                    => serialized_event,
              "to"                      => serialized_event,
              "sender"                  => {
                "id"       => user.public_id,
                "object"   => "user",
                "name"     => "Orpheus D",
                "email"    => "orpheus@hackclub.com",
                "admin"    => false,
                "auditor"  => false,
                "avatar"   => "https://gravatar.com/avatar/stubbed",
                "birthday" => nil,
              },
              "created_at"              => disbursement.created_at.iso8601(3)
            }
          ],
          "organization"               => serialized_event,
          "user"                       => {
            "id"      => recipient.public_id,
            "object"  => "user",
            "name"    => "recipient",
            "admin"   => false,
            "auditor" => false,
            "avatar"  => "https://gravatar.com/avatar/stubbed",
          },
          "created_at"                 => card_grant.created_at.iso8601(3)
        }
      )
    end

    it "reports validation errors" do
      user = create(:user, full_name: "Orpheus the Dinosaur", email: "orpheus@hackclub.com")
      event = create(:event, :with_positive_balance, name: "Test Event", plan_type: Event::Plan::HackClubAffiliate)
      create(:card_grant_setting, event:)
      create(:organizer_position, user:, event:)

      token = create(:api_token, user:)
      request.headers["Authorization"] = "Bearer #{token.plaintext_token}"

      post(
        :create,
        params: {
          event_id: event.friendly_id,
          **card_grant_params,
          purpose: "This is a very long purpose that should exceed the 30 character limit",
        },
        as: :json
      )

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body).to eq(
        {
          "error"    => "invalid_operation",
          "messages" => ["Purpose is too long (maximum is 30 characters)"]
        }
      )
    end

    it "refuses a keyword_lock that isn't a valid regular expression" do
      user = create(:user)
      event = create(:event, :with_positive_balance, plan_type: Event::Plan::HackClubAffiliate)
      create(:organizer_position, user:, event:)
      request.headers["Authorization"] = "Bearer #{create(:api_token, user:).plaintext_token}"

      post(:create, params: { event_id: event.friendly_id, **card_grant_params, keyword_lock: "HCB[" }, as: :json)

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body).to eq(
        {
          "error"    => "invalid_operation",
          "messages" => ["Keyword lock must be a valid regular expression (premature end of char-class)"]
        }
      )
    end

    it "handles downstream errors" do
      user = create(:user, full_name: "Orpheus the Dinosaur", email: "orpheus@hackclub.com")
      event = create(:event, :with_positive_balance, name: "Test Event", plan_type: Event::Plan::HackClubAffiliate)
      create(:card_grant_setting, event:)
      create(:organizer_position, user:, event:)

      token = create(:api_token, user:)
      request.headers["Authorization"] = "Bearer #{token.plaintext_token}"

      post(
        :create,
        params: {
          event_id: event.friendly_id,
          **card_grant_params,
          amount_cents: 12_345_67,
        },
        as: :json
      )

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body).to eq(
        {
          "error"    => "invalid_operation",
          "messages" => ["You don't have enough money to make this disbursement."]
        }
      )
    end
  end

  describe "#cancel" do
    it "logs one cancellation, credited to the API user" do
      allow(StripeService::Issuing::Card).to receive(:update)
      allow_any_instance_of(CardGrant).to receive(:transfer_money)
      allow_any_instance_of(CardGrant).to receive(:send_email)
      allow_any_instance_of(CardGrant).to receive(:zero!)
      allow_any_instance_of(StripeCard).to receive(:sync_from_stripe!) do |card|
        card.stripe_status = "canceled"
        card
      end
      allow_any_instance_of(UsersHelper).to receive(:gravatar_url).and_return("https://gravatar.com/avatar/stubbed")

      user = create(:user)
      event = create(:event, plan_type: Event::Plan::HackClubAffiliate)
      create(:organizer_position, user:, event:, role: :manager)
      card_grant = create(:card_grant, event:)
      token = create(:api_token, user:)
      request.headers["Authorization"] = "Bearer #{token.plaintext_token}"

      PublicActivity.with_tracking do
        post(:cancel, params: { id: card_grant.public_id }, as: :json)
      end

      expect(response).to have_http_status(:ok)
      expect(PublicActivity::Activity.where(trackable_type: %w[CardGrant StripeCard]).sole).to have_attributes(key: "card_grant.cancelled", trackable: card_grant, owner: user)
    end
  end

  describe "#update" do
    it "refuses a keyword_lock that isn't a valid regular expression" do
      user = create(:user)
      event = create(:event, :with_positive_balance, plan_type: Event::Plan::HackClubAffiliate)
      create(:organizer_position, user:, event:)
      card_grant = create(:card_grant, event:)
      request.headers["Authorization"] = "Bearer #{create(:api_token, user:).plaintext_token}"

      patch(:update, params: { id: card_grant.public_id, keyword_lock: "HCB[" }, as: :json)

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq(
        {
          "error"    => "invalid_record",
          "messages" => ["Keyword lock must be a valid regular expression (premature end of char-class)"]
        }
      )
      expect(card_grant.reload.keyword_lock).to be_nil
    end
  end
end
