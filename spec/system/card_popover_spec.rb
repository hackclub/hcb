# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Card popovers", type: :system do
  include WebAuthnSupport

  let_it_be(:user) { create(:user, phone_number: "+18556254225") }
  let_it_be(:event) { create(:event) }
  let_it_be(:card) { create(:stripe_card, :with_stripe_id, event:, stripe_cardholder: create(:stripe_cardholder, user:)) }
  let(:charge) do
    raw_pending_stripe_transaction = create(:raw_pending_stripe_transaction, stripe_card: card, amount_cents: -1234, stripe_merchant_category_code: "5462")
    create(:canonical_pending_transaction, raw_pending_stripe_transaction:, amount_cents: -1234, event:)
  end
  let(:item) { charge.local_hcb_code.ledger_item }
  let(:popover) { "#shared_popover" }
  let(:card_frame) { "#{popover} turbo-frame#stripe_card_#{card.public_id}" }

  before_all do
    create(:organizer_position_invite, :accepted, event:, user:)
  end

  before do
    charge

    @user_session = sign_in(user)
    visit event_cards_overview_path(event)
    click_on "No thanks, bring me straight to HCB"
    # The overlay fades out over a second and intercepts clicks until it is gone
    expect(page).to have_no_css(".welcome")
  end

  it "swaps a transaction into the open popover and returns to the card on back" do
    find("[data-popover-frame-id='stripe_card_#{card.public_id}']").click
    expect(page).to have_css("#{card_frame}[complete]")
    expect(page).to have_current_path(event_cards_overview_path(event, popover: stripe_card_path(card)))

    # Clicking a transaction used to close and reopen the popover, and the
    # close handler emptied the body it had just been filled with.
    find("#{popover} [data-popover-frame-id='#{item.public_id}']").click

    expect(page).to have_css("#{popover} turbo-frame##{item.public_id}[complete]")
    expect(page).to have_no_css(card_frame)
    expect(page).to have_current_path(event_cards_overview_path(event, popover: ledger_item_path(item)))

    go_back

    expect(page).to have_css("#{card_frame}[complete]")
    expect(page).to have_no_css("#{popover} turbo-frame##{item.public_id}")
    expect(page).to have_current_path(event_cards_overview_path(event, popover: stripe_card_path(card)))
  end

  it "shows the mobile ledger in the popover and the full one on the card's page" do
    find("[data-popover-frame-id='stripe_card_#{card.public_id}']").click

    within("#{card_frame}[complete]") do
      expect(page).to have_css("th", text: "Memo")
      expect(page).to have_no_css("th", text: "Date")
      expect(page).to have_css(".transaction__memo time")
    end

    visit stripe_card_path(card)

    expect(page).to have_css("th", text: "Date")
    expect(page).to have_no_css(".transaction__memo time")
  end

  it "authenticates passkey sudo mode once when revealing card details from the popover" do
    virtual_card = create(
      :stripe_card,
      :with_stripe_id,
      card_type: :virtual,
      initially_activated: true,
      event:,
      stripe_cardholder: card.stripe_cardholder
    )
    Flipper.enable(:sudo_mode_2015_07_21, user)
    create_webauthn_credential(user:)
    allow_any_instance_of(StripeCard).to receive(:secret_details).and_return({ number: "4242424242424242", cvc: "123" })
    @user_session.update!(created_at: 1.day.ago)

    script = <<~JS
      window.__passkeyCalls = 0;
      window.__pendingChallenge = null;
      navigator.credentials.get = (opts) => {
        window.__passkeyCalls += 1;
        if (window.__passkeyCalls > 1) {
          return Promise.reject(new DOMException("A request is already pending.", "OperationError"));
        }
        const bytes = new Uint8Array(opts.publicKey.challenge);
        window.__pendingChallenge = btoa(String.fromCharCode(...bytes))
          .replace(/\\+/g, "-").replace(/\\//g, "_").replace(/=+$/, "");
        return new Promise((resolve) => {
          window.__resolvePasskey = (payload) => {
            const fromBase64Url = (str) => {
              const b64 = str.replace(/-/g, "+").replace(/_/g, "/");
              const bin = atob(b64);
              const out = new Uint8Array(bin.length);
              for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
              return out.buffer;
            };
            resolve({
              type: payload.type,
              id: payload.id,
              rawId: fromBase64Url(payload.rawId),
              response: {
                clientDataJSON: fromBase64Url(payload.response.clientDataJSON),
                authenticatorData: fromBase64Url(payload.response.authenticatorData),
                signature: fromBase64Url(payload.response.signature),
                userHandle: payload.response.userHandle ? fromBase64Url(payload.response.userHandle) : null,
              },
              getClientExtensionResults: () => ({}),
            });
          };
        });
      };
    JS
    script_id = page.driver.browser.page.command("Page.addScriptToEvaluateOnNewDocument", source: script)["identifier"]

    begin
      visit event_cards_overview_path(event)

      find("[data-popover-frame-id='stripe_card_#{virtual_card.public_id}']").click
      expect(page).to have_css("#{popover} turbo-frame#stripe_card_#{virtual_card.public_id}[complete]")

      find("#{popover} a[href*='show_details=true']").click

      expect(page).to have_text("Confirm Access")
      page.document.synchronize do
        raise Capybara::ElementNotFound unless evaluate_script("window.__pendingChallenge")
      end

      expect(evaluate_script("window.__passkeyCalls")).to eq(1)
      expect(page).to have_no_css(".error-card:not(.hidden)")

      challenge = evaluate_script("window.__pendingChallenge")
      assertion = get_webauthn_credential(challenge:)

      execute_script("window.__resolvePasskey(#{assertion.to_json})")

      expect(page).to have_text("4242 4242 4242 4242")
      expect(page).to have_text("123")
    ensure
      page.driver.browser.page.command("Page.removeScriptToEvaluateOnNewDocument", identifier: script_id)
    end
  end
end
