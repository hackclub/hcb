# frozen_string_literal: true

require "rails_helper"

RSpec.describe CardGrantsController do
  include SessionSupport
  render_views

  describe "#show" do
    let(:event) { create(:event, :with_positive_balance, plan_type: Event::Plan::HackClubAffiliate) }

    it "renders the card, rules and transactions for the grantee" do
      card_grant = create(:card_grant, event:, merchant_lock: ["abc123"])
      card_grant.update_columns(user_id: card_grant.stripe_card.user.id)
      create_session(card_grant.user.reload, verified: true)

      get(:show, params: { id: card_grant.hashid })

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Billing address")
      expect(response.body).to include("Show details")
      expect(response.body).to include("What you can spend it on")
      expect(response.body).to include("Upload a receipt for every purchase")
      expect(response.body).not_to include("Merchant IDs")
    end

    it "renders the activation prompt before the card exists" do
      card_grant = create(:card_grant, event:)
      card_grant.update!(stripe_card: nil)
      create_session(card_grant.user, verified: true)

      get(:show, params: { id: card_grant.hashid })

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Accept your grant")
      expect(response.body).not_to include("Billing address")
    end

    it "shows an organizer the masked card but not the grantee's billing address or PIN" do
      organizer = create(:user)
      card_grant = create(:card_grant, event:, merchant_lock: ["abc123"])
      card_grant.stripe_card.update_columns(cash_withdrawal_enabled: true)
      create(:organizer_position, user: organizer, event:)
      create_session(organizer, verified: true)

      get(:show, params: { id: card_grant.hashid, show_details: "true" })

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Virtual card")
      expect(response.body).to include("Spending controls")
      expect(response.body).to include("Merchant IDs: abc123")
      expect(response.body).to include("Name on card")
      expect(response.body).to include(card_grant.stripe_card.hidden_card_number_with_last_four)
      expect(response.body).not_to include("Billing address")
      expect(response.body).not_to include("Show details")
      expect(response.body).not_to include("card-pin")
    end

    it "shows defrost copy, not the freeze copy, once the grantee's card is frozen" do
      card_grant = create(:card_grant, event:)
      card_grant.update_columns(user_id: card_grant.stripe_card.user.id)
      card_grant.stripe_card.update_columns(stripe_status: "inactive")
      create_session(card_grant.user.reload, verified: true)

      get(:show, params: { id: card_grant.hashid })

      expect(response.body).to include("Card frozen")
      expect(response.body).not_to include("Pause spending instantly")
    end

    it "shows a frozen notice above the card when the grantee's card is frozen" do
      card_grant = create(:card_grant, event:)
      card_grant.update_columns(user_id: card_grant.stripe_card.user.id)
      card_grant.stripe_card.update_columns(stripe_status: "inactive", initially_activated: true)
      create_session(card_grant.user.reload, verified: true)

      get(:show, params: { id: card_grant.hashid })

      expect(response.body).to include("This card is frozen")
      expect(response.body).to include("status bg-warning")
    end

    it "tells the grantee who to contact when someone else froze their card" do
      allow(User).to receive(:system_user).and_return(create(:user, email: User::SYSTEM_USER_EMAIL))
      organizer = create(:user)
      create(:organizer_position, user: organizer, event:)
      card_grant = create(:card_grant, event:)
      card_grant.update_columns(user_id: card_grant.stripe_card.user.id)
      card_grant.setting.update!(support_url: "mailto:help@example.com")
      card_grant.stripe_card.update_columns(event_id: event.id, stripe_status: "inactive", initially_activated: true, last_frozen_by_id: organizer.id)
      create_session(card_grant.user.reload, verified: true)

      get(:show, params: { id: card_grant.hashid })

      expect(response.body).to include(ERB::Util.h("ask #{organizer.name} or a manager of #{event.name} to defrost it"))
      expect(response.body).to include(ERB::Util.h("Ask a manager of #{event.name} to defrost it"))
      expect(response.body).to include(ERB::Util.h("Email #{event.name}"))
      expect(response.body).not_to include("You don&#39;t have permission")
    end

    it "explains a canceled grant to the grantee without the spending rules" do
      card_grant = create(:card_grant, event:)
      card_grant.update_columns(user_id: card_grant.stripe_card.user.id, status: :canceled)
      card_grant.stripe_card.update_columns(stripe_status: "canceled")
      create_session(card_grant.user.reload, verified: true)

      get(:show, params: { id: card_grant.hashid })

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("This grant has been canceled")
      expect(response.body).to include("Canceled on")
      expect(response.body).to include("Your card")
      expect(response.body).to include("Upload a receipt for every purchase")
      expect(response.body).not_to include("What you can spend it on")
      expect(response.body).not_to include("Pause spending instantly")
      expect(response.body).not_to include("grant-section__icon")
    end

    it "explains a grant canceled before the card was activated" do
      card_grant = create(:card_grant, event:)
      card_grant.update!(stripe_card: nil)
      card_grant.update_columns(status: :canceled)
      create_session(card_grant.user, verified: true)

      get(:show, params: { id: card_grant.hashid })

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("canceled before the card was activated")
      expect(response.body).not_to include("Activate your grant card")
      expect(response.body).not_to include("Name on card")
    end

    it "explains an expired grant to an organizer" do
      organizer = create(:user)
      card_grant = create(:card_grant, event:)
      card_grant.update_columns(status: :expired)
      card_grant.stripe_card.update_columns(stripe_status: "canceled")
      create(:organizer_position, user: organizer, event:)
      create_session(organizer, verified: true)

      get(:show, params: { id: card_grant.hashid })

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("This grant expired on <time")
      expect(response.body).not_to include("&lt;time")
      expect(response.body).to include("Expired on")
      expect(response.body).to include("Spending controls")
      expect(response.body).to include("status bg-muted")
    end

    it "links the grantee to the reimbursement report once converted" do
      card_grant = create(:card_grant, event:)
      card_grant.update_columns(user_id: card_grant.stripe_card.user.id, status: :converted_to_reimbursement)
      card_grant.stripe_card.update_columns(stripe_status: "canceled")
      create(:reimbursement_report, event:, user: card_grant.user.reload, card_grant:)
      create_session(card_grant.user, verified: true)

      get(:show, params: { id: card_grant.hashid })

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("converted into a reimbursement report")
      expect(response.body).to include("View reimbursement report")
      expect(response.body).not_to include("Name on card")
      expect(response.body).not_to include("This grant has been canceled")
    end

    it "tells an organizer the grantee hasn't activated the grant yet" do
      organizer = create(:user)
      card_grant = create(:card_grant, event:)
      card_grant.update!(stripe_card: nil)
      create(:organizer_position, user: organizer, event:)
      create_session(organizer, verified: true)

      get(:show, params: { id: card_grant.hashid })

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("to accept this grant")
      expect(response.body).to include("status bg-info")
      expect(response.body).not_to include("Virtual card")
    end

    it "explains why cancel is disabled for a member who can't cancel" do
      create(:organizer_position, event:, role: :manager)
      member = create(:user)
      create(:organizer_position, user: member, event:, role: :member)
      card_grant = create(:card_grant, event:)
      create_session(member, verified: true)

      get(:show, params: { id: card_grant.hashid })

      expect(response.body).to include("You don&#39;t have permission to perform this action")
      expect(response.body).not_to include("Return the balance to")
    end

    it "shows the grantee help articles" do
      card_grant = create(:card_grant, event:)
      card_grant.update_columns(user_id: card_grant.stripe_card.user.id)
      create_session(card_grant.user.reload, verified: true)

      get(:show, params: { id: card_grant.hashid })

      expect(response.body).to include("All articles")
      expect(response.body).to include("My card was declined")
      expect(response.body).to include("I&#39;m out of funds")
      expect(response.body).to include("I have multiple grants")
    end

    it "puts the eye toggle on the card number and CVC for the grantee" do
      card_grant = create(:card_grant, event:)
      card_grant.update_columns(user_id: card_grant.stripe_card.user.id)
      create_session(card_grant.user.reload, verified: true)

      get(:show, params: { id: card_grant.hashid })

      toggles = response.parsed_body.css(".grant-row a.grant-row__reveal")
      expect(toggles.size).to eq(2)
      expect(toggles.map { |toggle| toggle["aria-label"] }.uniq).to eq(["Reveal card details"])
      expect(toggles.first["href"]).to include("show_details=true")

      allow_any_instance_of(StripeCard).to receive(:full_card_number).and_return("4242424242424242")
      allow_any_instance_of(StripeCard).to receive(:cvc).and_return("123")

      get(:show, params: { id: card_grant.hashid, show_details: "true" })

      expect(response.body).to include("4242 4242 4242 4242")
      toggles = response.parsed_body.css(".grant-row a.grant-row__reveal")
      expect(toggles.map { |toggle| toggle["aria-label"] }.uniq).to eq(["Hide card details"])
      expect(toggles.first["href"]).to include("show_details=false")
    end

    it "surfaces the organization's support channel to the grantee" do
      card_grant = create(:card_grant, event:)
      card_grant.update_columns(user_id: card_grant.stripe_card.user.id)
      card_grant.setting.update!(support_url: "https://hackclub.slack.com/archives/C123")
      create_session(card_grant.user.reload, verified: true)

      get(:show, params: { id: card_grant.hashid })

      # Beside the spending limits, and again in its own card under the controls.
      note_link = response.parsed_body.at_css(".grant-limits__note a.btn")
      expect(note_link["href"]).to eq("https://hackclub.slack.com/archives/C123")
      expect(note_link.text).to include("Contact #{event.name} on Slack")
      contact = response.parsed_body.at_css(".grant-assist > .grant-contact")
      expect(contact.at_css("a.btn")["href"]).to eq("https://hackclub.slack.com/archives/C123")
      expect(contact.text).to include("Questions about this grant?")
      expect(response.parsed_body.at_css(".grant-help .grant-support")).to be_nil
    end

    it "opens the organization's support message from every contact button" do
      card_grant = create(:card_grant, event:)
      card_grant.update_columns(user_id: card_grant.stripe_card.user.id)
      card_grant.setting.update!(support_message: "Find us in #grants-help", support_url: "mailto:help@example.com")
      create_session(card_grant.user.reload, verified: true)

      get(:show, params: { id: card_grant.hashid })

      modal_id = "support_card_grant_#{card_grant.id}"
      expect(response.parsed_body.css("##{modal_id}").size).to eq(1)
      expect(response.parsed_body.at_css("##{modal_id}").text).to include("Find us in #grants-help")
      expect(response.parsed_body.css("[data-modal='#{modal_id}']").size).to eq(2)
    end

    it "omits the support buttons when the organization hasn't set up support" do
      card_grant = create(:card_grant, event:)
      card_grant.update_columns(user_id: card_grant.stripe_card.user.id)
      create_session(card_grant.user.reload, verified: true)

      get(:show, params: { id: card_grant.hashid })

      expect(response.parsed_body.at_css(".grant-limits__note .btn")).to be_nil
      expect(response.body).not_to include("Questions about this grant?")
      expect(response.body).to include("Common questions")
    end

    it "lets the grantee contact the organization about a canceled grant" do
      card_grant = create(:card_grant, event:)
      card_grant.update_columns(user_id: card_grant.stripe_card.user.id, status: :canceled)
      card_grant.stripe_card.update_columns(stripe_status: "canceled")
      card_grant.setting.update!(support_url: "mailto:help@example.com")
      create_session(card_grant.user.reload, verified: true)

      get(:show, params: { id: card_grant.hashid })

      expect(response.parsed_body.at_css("a[href='mailto:help@example.com']").text).to include("Email #{event.name}")
    end

    it "keeps the grantee help articles off the organizer's view" do
      organizer = create(:user)
      card_grant = create(:card_grant, event:)
      create(:organizer_position, user: organizer, event:)
      create_session(organizer, verified: true)

      get(:show, params: { id: card_grant.hashid })

      expect(response.body).not_to include("All articles")
    end

    it "lets a member copy the email the grant was sent to" do
      member = create(:user)
      card_grant = create(:card_grant, event:)
      card_grant.user.update_columns(email: "changed@example.com")
      create(:organizer_position, user: member, event:, role: :member)
      create_session(member, verified: true)

      get(:show, params: { id: card_grant.hashid })

      expect(response.parsed_body.at_css("[data-clipboard-text-value='#{card_grant.email}']")).to be_present
      expect(response.body).not_to include("changed@example.com")
    end

    it "keeps the copyable email off a reader's view" do
      reader = create(:user)
      card_grant = create(:card_grant, event:)
      create(:organizer_position, user: reader, event:, role: :reader)
      create_session(reader, verified: true)

      get(:show, params: { id: card_grant.hashid })

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.at_css("[data-clipboard-text-value='#{card_grant.email}']")).to be_nil
    end

    it "still lets a member copy the email once the grant is canceled" do
      member = create(:user)
      card_grant = create(:card_grant, event:)
      card_grant.update_columns(status: :canceled)
      create(:organizer_position, user: member, event:, role: :member)
      create_session(member, verified: true)

      get(:show, params: { id: card_grant.hashid })

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.at_css("[data-clipboard-text-value='#{card_grant.email}']")).to be_present
    end

    it "keeps the copyable email off a reader's view once the grant is canceled" do
      reader = create(:user)
      card_grant = create(:card_grant, event:)
      card_grant.update_columns(status: :canceled)
      create(:organizer_position, user: reader, event:, role: :reader)
      create_session(reader, verified: true)

      get(:show, params: { id: card_grant.hashid })

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.at_css("[data-clipboard-text-value='#{card_grant.email}']")).to be_nil
    end

    it "keeps the copyable email off the grantee's view" do
      card_grant = create(:card_grant, event:)
      card_grant.update_columns(user_id: card_grant.stripe_card.user.id)
      create_session(card_grant.user.reload, verified: true)

      get(:show, params: { id: card_grant.hashid })

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.at_css("[data-clipboard-text-value='#{card_grant.email}']")).to be_nil
    end
  end

  describe "read-only grant settings" do
    it "allows members to view, but not edit, grant settings" do
      member = create(:user)
      event = create(:event, :with_positive_balance, plan_type: Event::Plan::HackClubAffiliate)
      create(:organizer_position, user: member, event:, role: :member)
      card_grant = create(:card_grant, event:)
      create_session(member, verified: true)

      get(:edit_purpose, params: { event_id: event.friendly_id, id: card_grant.hashid })

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.at_css("[name='card_grant[purpose]']")["disabled"]).to eq("disabled")
      expect(response.parsed_body.at_css("[value='Save']")["disabled"]).to eq("disabled")

      original_purpose = card_grant.purpose
      patch(:update, params: {
              id: card_grant.hashid,
              card_grant: { purpose: "Updated purpose" }
            })

      expect(flash[:error]).to match(/not authorized/i)
      expect(card_grant.reload.purpose).to eq(original_purpose)
    end
  end

  describe "#card_index" do
    before do
      allow_any_instance_of(CardGrant).to receive(:transfer_money)
    end

    let(:user) { create(:user) }
    let(:event) { create(:event, plan_type: Event::Plan::HackClubAffiliate) }
    let!(:not_activated) { create(:card_grant, event:, stripe_card: nil, purpose: "conference travel") }
    let!(:accepted) { create(:card_grant, event:, purpose: "lunch stipend") }

    before do
      create(:organizer_position, user:, event:)
      create_session(user, verified: true)
      request.headers["Turbo-Frame"] = "card_grant_card_overview"
    end

    it "filters grants by state" do
      get(:card_index, params: { event_id: event.friendly_id, status: "not_activated" })

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(not_activated.purpose)
      expect(response.body).not_to include(accepted.purpose)
    end

    it "renders the status filter menu + chips" do
      get(:card_index, params: { event_id: event.friendly_id })
      expect(response.body).to include("Add status filters")
      expect(response.body).to include("Invited")

      get(:card_index, params: { event_id: event.friendly_id, status: "not_activated" })
      expect(response.body).to include("Clear status filters")

      expect(response.body).to include("Invited")
      expect(response.body).not_to include("Not activated")
    end

    it "shows all grants when the status parameter is invalid" do
      get(:card_index, params: { event_id: event.friendly_id, status: "bogus" })

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(not_activated.purpose)
      expect(response.body).to include(accepted.purpose)

      expect(response.body).not_to include("Clear status filters")
    end

    it "shows all grants when the status is not a string" do
      get(:card_index, params: { event_id: event.friendly_id, status: ["not_activated"] })

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(not_activated.purpose)
      expect(response.body).to include(accepted.purpose)
      expect(response.body).not_to include("Clear status filters")
    end

    it "keeps status filter when searching" do
      get(:card_index, params: { event_id: event.friendly_id, status: "not_activated" })

      hidden_status = response.parsed_body.at_css("form input[type='hidden'][name='status']")
      expect(hidden_status["value"]).to eq("not_activated")
    end

    it "redirects direct visits to grants page with filters" do
      request.headers["Turbo-Frame"] = nil

      get(:card_index, params: { event_id: event.friendly_id, status: "not_activated", q: "travel" })

      expect(response).to redirect_to(event_card_grant_overview_path(event, status: "not_activated", q: "travel"))
    end
  end

  describe "#index" do
    before do
      allow_any_instance_of(CardGrant).to receive(:transfer_money)
    end

    it "allows filter changes to update the page url" do
      user = create(:user)
      event = create(:event, plan_type: Event::Plan::HackClubAffiliate)
      create(:card_grant, event:)
      create(:organizer_position, user:, event:)
      create_session(user, verified: true)

      get(:index, params: { event_id: event.friendly_id })

      frame = response.parsed_body.at_css("turbo-frame#card_grant_card_overview")
      expect(frame["data-turbo-action"]).to eq("advance")
    end
  end

  describe "#new" do
    it "renders successfully" do
      user = create(:user)
      event = create(:event)
      create(:organizer_position, user:, event:)
      create_session(user, verified: true)

      expect(event.card_grant_setting).to be_nil

      get(:new, params: { event_id: event.friendly_id })

      expect(response).to have_http_status(:ok)
      expect(event.reload.card_grant_setting).to be_present
    end

    it "uses the email param to pre-fill the email field" do
      user = create(:user)
      event = create(:event)
      create(:organizer_position, user:, event:)
      create_session(user, verified: true)

      expect(event.card_grant_setting).to be_nil

      get(:new, params: { event_id: event.friendly_id, email: "orpheus@hackclub.com" })

      expect(response).to have_http_status(:ok)
      expect(event.reload.card_grant_setting).to be_present
      input = response.parsed_body.css("[name='card_grant[email]']").sole
      expect(input.get_attribute("value")).to eq("orpheus@hackclub.com")
    end

    it "uses the purpose and instructions params to pre-fill the form" do
      user = create(:user)
      event = create(:event)
      create(:organizer_position, user:, event:)
      create_session(user, verified: true)

      get(:new, params: { event_id: event.friendly_id, purpose: "iPad Grant", instructions: "Please only buy an iPad." })

      expect(response).to have_http_status(:ok)
      purpose = response.parsed_body.css("[name='card_grant[purpose]']").sole
      expect(purpose.get_attribute("value")).to eq("iPad Grant")
      instructions = response.parsed_body.css("[name='card_grant[instructions]']").sole
      expect(instructions.text.strip).to eq("Please only buy an iPad.")
    end
  end

  describe "#card_index" do
    def create_grant(event:, full_name:, email:)
      user = create(:user, full_name:, email:)
      create(:card_grant, event:, user:, email:, purpose: "Pizza")
    end

    def search(event, query)
      request.headers["Turbo-Frame"] = "card_grant_card_overview"
      get(:card_index, params: { event_id: event.friendly_id, q: query })
      expect(response).to have_http_status(:ok)
      response.parsed_body.css("a[href*='/spending']").map { |a| a["href"] }
    end

    it "lets organizers search by email and full name" do
      organizer = create(:user)
      event = create(:event, :with_positive_balance, plan_type: Event::Plan::HackClubAffiliate)
      create(:organizer_position, user: organizer, event:, role: :member)
      card_grant = create_grant(event:, full_name: "Orpheus Dinosaur", email: "orpheus@hackclub.com")
      create_session(organizer, verified: true)

      expect(search(event, "orpheus@hackclub.com")).to eq([spending_card_grant_path(card_grant)])
      expect(search(event, "Dinosaur")).to eq([spending_card_grant_path(card_grant)])
    end

    it "doesn't let non-organizers search by email or full name" do
      event = create(:event, :with_positive_balance, plan_type: Event::Plan::HackClubAffiliate)
      card_grant = create_grant(event:, full_name: "Orpheus Dinosaur", email: "orpheus@hackclub.com")

      expect(search(event, "orpheus@hackclub.com")).to be_empty
      expect(search(event, "Dinosaur")).to be_empty

      # ...but they can still search over what the page shows them.
      expect(search(event, "Pizza")).to eq([spending_card_grant_path(card_grant)])
    end
  end

  describe "#create" do
    def card_grant_params
      {
        amount_cents: "123.45",
        email: "recipient@example.com",
        invite_message: "this is a really cool card grant",
        purpose: "Raffle prize",
        one_time_use: "true",
        pre_authorization_required: "true",
        instructions: "Here's a card grant for your raffle prize"
      }
    end

    it "creates a card grant" do
      user = create(:user)
      event = create(:event, :with_positive_balance, plan_type: Event::Plan::HackClubAffiliate)
      create(:card_grant_setting, event:)
      create(:organizer_position, user:, event:)
      create_session(user, verified: true)

      post(
        :create,
        params: {
          event_id: event.friendly_id,
          card_grant: card_grant_params,
        }
      )

      expect(response).to redirect_to(event_transfers_path(event))
      card_grant = event.card_grants.sole
      expect(card_grant.amount_cents).to eq(123_45)
      expect(card_grant.email).to eq("recipient@example.com")
      expect(card_grant.purpose).to eq("Raffle prize")
      expect(card_grant.one_time_use).to eq(true)
      expect(card_grant.pre_authorization_required).to eq(true)
      expect(card_grant.instructions).to eq("Here's a card grant for your raffle prize")
    end

    it "handles validation errors" do
      user = create(:user)
      event = create(:event, :with_positive_balance, plan_type: Event::Plan::HackClubAffiliate)
      create(:card_grant_setting, event:)
      create(:organizer_position, user:, event:)
      create_session(user, verified: true)

      post(
        :create,
        params: {
          event_id: event.friendly_id,
          card_grant: {
            **card_grant_params,
            purpose: "This is a very long purpose that should exceed the 30 character limit"
          }
        }
      )

      expect(event.card_grants).to be_empty
      expect(response).to have_http_status(:unprocessable_content)
      expect(flash[:error]).to eq("Purpose is too long (maximum is 30 characters)")
    end

    it "handles downstream errors" do
      user = create(:user)
      event = create(:event, :with_positive_balance, plan_type: Event::Plan::HackClubAffiliate)
      create(:card_grant_setting, event:)
      create(:organizer_position, user:, event:)
      create_session(user, verified: true)

      post(
        :create,
        params: {
          event_id: event.friendly_id,
          card_grant: {
            **card_grant_params,
            amount_cents: "12345.67",
          }
        }
      )

      expect(event.card_grants).to be_empty
      expect(response).to have_http_status(:unprocessable_content)
      expect(flash[:error]).to eq("You don't have enough money to make this disbursement.")
    end
  end

  describe "rows on the new ledger" do
    let(:event) { create(:event, :with_positive_balance, plan_type: Event::Plan::HackClubAffiliate) }
    let(:grantee) { create(:user) }
    let(:card_grant) do
      card = create(:stripe_card, :with_stripe_id, event:, stripe_cardholder: create(:stripe_cardholder, user: grantee))
      create(:card_grant, event:, user: grantee, stripe_card: card)
    end
    let!(:item) do
      # A bare factory CPT gets an "HCB-000-<id>" code, which collides with the
      # event's positive balance CT whenever the two happen to share an id and
      # merges them into one ledger item. A Stripe transaction keys the code on
      # its iauth id instead.
      item = create(:canonical_pending_transaction, event:, amount_cents: -1000, raw_pending_stripe_transaction: create(:raw_pending_stripe_transaction, stripe_card: card_grant.stripe_card)).local_hcb_code.ledger_item
      Ledger::Mapping.map_primary!(ledger: card_grant.ledger, ledger_item: item, mapped_by: create(:user, :make_admin))
      item.refresh!
      item
    end

    def page
      Nokogiri::HTML5(response.body)
    end

    it "ends each ledger row in receipt upload buttons" do
      user = create(:user)
      create(:organizer_position, user:, event:, role: :member)
      create_session(user, verified: true)

      get(:show, params: { id: card_grant.hashid })

      expect(item.reload).to be_missing_receipt
      cell = page.at_css("tr.transaction > td##{ActionView::RecordIdentifier.dom_id(item, :receipt_action)}")
      expect(cell).to be_present

      form = cell.at_css("form[action='#{receipts_path}']")
      expect(form.at_css("input[name='receiptable_type']")["value"]).to eq("Ledger::Item")
      expect(form.at_css("input[name='receiptable_id']")["value"]).to eq(item.id.to_s)
      expect(form.at_css("input[type='file'][name='file[]']")).to be_present
      expect(cell.text).to include("Upload receipt")

      frame = cell.at_css("turbo-frame##{ActionView::RecordIdentifier.dom_id(item, :link_modal)}")
      expect(frame["src"]).to eq(link_modal_receipts_path(receiptable_type: "Ledger::Item", receiptable_id: item.id))
      expect(frame["loading"]).to eq("lazy")
    end

    it "leaves the cell empty for users who can't upload receipts" do
      reader = create(:user)
      create(:organizer_position, user: reader, event:, role: :reader)
      create_session(reader, verified: true)

      get(:show, params: { id: card_grant.hashid })

      rows = page.css("tbody tr.transaction")
      expect(rows).to be_present
      expect(rows.map { |row| row.css("> td").length }.uniq).to eq([page.css("thead th").length])
      expect(page.at_css(".transaction__receipt-action")).to be_nil
      expect(page.at_css("form[action='#{receipts_path}']")).to be_nil
    end

    it "doesn't add them to the public spending page" do
      user = create(:user)
      create(:organizer_position, user:, event:, role: :member)
      create_session(user, verified: true)

      get(:spending, params: { id: card_grant.hashid, frame: true })

      expect(page.css("tbody tr.transaction")).to be_present
      expect(page.at_css(".transaction__receipt-action")).to be_nil
    end

    it "links each charge to its transaction page for the grantee" do
      create_session(grantee, verified: true)

      get(:show, params: { id: card_grant.hashid })

      link = page.at_css("tbody tr.transaction td.transaction__memo a[href='#{ledger_item_path(item)}']")
      expect(link).to be_present
      expect(link["data-popover-src"]).to eq(item.popover_path)
      expect(link["data-popover-frame-id"]).to eq(item.public_id)
    end
  end

  describe "topup" do
    it "tops up a card grant" do
      user = create(:user)
      event = create(:event, :with_positive_balance, plan_type: Event::Plan::HackClubAffiliate)
      create(:organizer_position, user:, event:)
      create_session(user, verified: true)

      card_grant = create(
        :card_grant,
        event:,
        sent_by: user,
        amount_cents: 12_34
      )

      post(
        :topup,
        params: {
          event_id: event.friendly_id,
          id: card_grant.hashid,
          amount: "56.78"
        }
      )

      expect(flash[:success]).to eq("Grant topped up.")
      expect(response).to redirect_to(card_grant_path(card_grant))

      expect(card_grant.reload.balance).to eq(Money.new(69_12, :usd))

      disbursement = event.disbursements.last
      expect(disbursement.amount).to eq(56_78)
      expect(disbursement.source_event).to eq(event)
      expect(disbursement.event).to eq(event)
      expect(disbursement.source_subledger_id).to be_nil
      expect(disbursement.destination_subledger_id).to eq(card_grant.subledger_id)
      expect(disbursement.requested_by_id).to eq(user.id)
    end

    it "handles downstream errors" do
      user = create(:user)
      event = create(:event, :with_positive_balance, plan_type: Event::Plan::HackClubAffiliate)
      create(:organizer_position, user:, event:)
      create_session(user, verified: true)

      card_grant = create(
        :card_grant,
        event:,
        sent_by: user,
        amount_cents: 12_34
      )

      expect do
        post(
          :topup,
          params: {
            event_id: event.friendly_id,
            id: card_grant.hashid,
            amount: "12345.67"
          }
        )
      end.not_to change(event.disbursements, :count)

      expect(flash[:error]).to eq("You don't have enough money to make this disbursement.")
      expect(response).to redirect_to(card_grant_path(card_grant))

      expect(card_grant.reload.balance).to eq(Money.new(12_34, :usd))
    end
  end

  describe "#accept_as_reimbursement" do
    def setup_grant(*traits, reimbursement_conversions_enabled: true, **overrides)
      event = create(:event, :with_positive_balance, plan_type: Event::Plan::HackClubAffiliate)
      create(:card_grant_setting, event:, reimbursement_conversions_enabled:)
      create(
        :card_grant,
        :pending_invite,
        *traits,
        **{ event:, amount_cents: 10_00 }.merge(overrides)
      )
    end

    it "opens a reimbursement report and redirects to it" do
      card_grant = setup_grant
      allow(User).to receive(:system_user).and_return(create(:user, email: User::SYSTEM_USER_EMAIL))
      create_session(card_grant.user, verified: true)

      expect do
        post(:accept_as_reimbursement, params: { id: card_grant.hashid })
      end.to change(Reimbursement::Report, :count).by(1)

      report = card_grant.reload.reimbursement_report
      expect(report).to be_present
      expect(response).to redirect_to(report)
      expect(flash[:success]).to eq("Opened a reimbursement report for your grant.")
    end

    it "redirects idempotently to the existing reimbursement report on retry even after conversion" do
      card_grant = setup_grant
      existing = create(:reimbursement_report, event: card_grant.event, user: card_grant.user, card_grant:)
      card_grant.update_column(:status, CardGrant.statuses[:converted_to_reimbursement])
      create_session(card_grant.user, verified: true)

      expect do
        post(:accept_as_reimbursement, params: { id: card_grant.hashid })
      end.not_to change(Reimbursement::Report, :count)

      expect(response).to redirect_to(existing)
    end

    it "does not authorize acceptance when reimbursement reports are disabled on the event" do
      card_grant = setup_grant(reimbursement_conversions_enabled: false)
      create_session(card_grant.user, verified: true)

      expect do
        post(:accept_as_reimbursement, params: { id: card_grant.hashid })
      end.not_to change(Reimbursement::Report, :count)

      expect(flash[:error]).to eq("You are not authorized to perform this action.")
    end

    it "does not authorize acceptance once a virtual card has been activated" do
      # Converting an activated grant is `#convert_to_reimbursement_report`, not this action.
      event = create(:event, :with_positive_balance, plan_type: Event::Plan::HackClubAffiliate)
      create(:card_grant_setting, event:)
      card_grant = create(:card_grant, event:, amount_cents: 10_00)
      create_session(card_grant.user, verified: true)

      expect do
        post(:accept_as_reimbursement, params: { id: card_grant.hashid })
      end.not_to change(Reimbursement::Report, :count)

      expect(flash[:error]).to eq("You are not authorized to perform this action.")
    end

    it "does not authorize acceptance while pre-authorization is outstanding" do
      card_grant = setup_grant(pre_authorization_required: true)
      expect(card_grant.pre_authorization).to be_draft
      create_session(card_grant.user, verified: true)

      expect do
        post(:accept_as_reimbursement, params: { id: card_grant.hashid })
      end.not_to change(Reimbursement::Report, :count)

      expect(flash[:error]).to eq("You are not authorized to perform this action.")
    end
  end

  describe "#show" do
    def render_show(reimbursement_conversions_enabled: true)
      event = create(:event, :with_positive_balance, plan_type: Event::Plan::HackClubAffiliate)
      create(:card_grant_setting, event:, reimbursement_conversions_enabled:)
      card_grant = create(:card_grant, :pending_invite, event:, amount_cents: 10_00, instructions: "Buy **pizza**", purpose: "Pizza")
      create_session(card_grant.user, verified: true)
      get(:show, params: { id: card_grant.hashid })
      expect(response).to have_http_status(:ok)
      response.parsed_body
    end

    it "renders the card-only invitation when reimbursement reports are disabled" do
      body = render_show(reimbursement_conversions_enabled: false)
      expect(body.css("form[action*='activate']").length).to eq(1)
      expect(body.css("input[name='terms'][required]").length).to eq(1)
      expect(body.to_s).not_to include("accept_as_reimbursement")
    end

    it "renders the radio-card picker with a disabled default CTA when reimbursement reports are enabled" do
      body = render_show(reimbursement_conversions_enabled: true)
      form = body.css("form[action*='activate']").sole
      expect(form.css("input[type='radio'][name='acceptance_method']").map { |r| r["value"] }).to eq(%w[card reimbursement])
      expect(form.css("input[name='purpose'][required]").length).to eq(1)
      expect(form.css("input[name='policy'][required]").length).to eq(1)
      # Card Issuing Terms live in a disabled/hidden fieldset until Virtual card is chosen.
      terms_fieldset = form.css("fieldset").sole
      expect(terms_fieldset.get_attribute("hidden")).not_to be_nil
      expect(terms_fieldset.get_attribute("disabled")).not_to be_nil
      expect(terms_fieldset.css("input[type='checkbox'][name='terms'][required]").length).to eq(1)

      placeholder = form.css("button[type='button']").sole
      expect(placeholder.text.strip).to eq("Select an option to continue")
      expect(placeholder.get_attribute("disabled")).not_to be_nil

      submits = form.css("button[type='submit']")
      expect(submits.map { |s| s.text.strip }).to eq(["Get a virtual card", "Open a reimbursement"])
      expect(submits[0].get_attribute("formaction")).to include("/activate")
      expect(submits[0].get_attribute("disabled")).not_to be_nil
      expect(submits[1].get_attribute("formaction")).to include("/accept_as_reimbursement")
      expect(submits[1].get_attribute("disabled")).not_to be_nil
      expect(submits[1].get_attribute("data-turbo-confirm")).to be_present
      expect(body.to_s.scan("Buy <strong>pizza</strong>").length).to eq(1)
    end

    it "renders a converted grant safely even if its reimbursement report was soft-deleted" do
      event = create(:event, :with_positive_balance, plan_type: Event::Plan::HackClubAffiliate)
      create(:card_grant_setting, event:)
      card_grant = create(:card_grant, :pending_invite, event:, amount_cents: 10_00)
      report = create(:reimbursement_report, event:, user: card_grant.user, card_grant:)
      card_grant.update_column(:status, CardGrant.statuses[:converted_to_reimbursement])
      report.destroy!
      create_session(card_grant.user, verified: true)

      get(:show, params: { id: card_grant.hashid })

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("This grant was converted into a reimbursement report")
      expect(response.body).to include("Converted on")
      expect(response.body).not_to include("View reimbursement report")
    end
  end

  describe "#activate" do
    it "refuses to activate a card unless the Card Issuing Terms are agreed to" do
      event = create(:event, :with_positive_balance, plan_type: Event::Plan::HackClubAffiliate)
      create(:card_grant_setting, event:)
      card_grant = create(:card_grant, :pending_invite, event:, amount_cents: 10_00)
      create_session(card_grant.user, verified: true)

      post(:activate, params: { id: card_grant.hashid })

      expect(card_grant.reload.stripe_card).to be_nil
      expect(flash[:error]).to eq("You must agree to the Card Issuing Terms to activate a virtual card.")
    end
  end

  describe "#edit_actions" do
    it "renders the converted-grant blankslate without calling a removed predicate" do
      member = create(:user)
      event = create(:event, :with_positive_balance, plan_type: Event::Plan::HackClubAffiliate)
      create(:organizer_position, user: member, event:, role: :member)
      create(:card_grant_setting, event:)
      card_grant = create(:card_grant, :pending_invite, event:, amount_cents: 10_00)
      create(:reimbursement_report, event:, user: card_grant.user, card_grant:)
      card_grant.update_column(:status, CardGrant.statuses[:converted_to_reimbursement])
      create_session(member, verified: true)

      get(:edit_actions, params: { event_id: event.friendly_id, id: card_grant.hashid })

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("converted into a reimbursement report")
    end
  end
end
