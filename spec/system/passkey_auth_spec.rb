# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Passkey sign-in", type: :system do
  def install_webauthn_stub(delayed_conditional: false)
    script = <<~JS
      window.__passkeyCalls = [];
      let resolveAvail;
      window.__availPromise = new Promise(r => { resolveAvail = r; });
      window.__resolveAvail = () => resolveAvail(true);
      Object.defineProperty(PublicKeyCredential, "isConditionalMediationAvailable", {
        value: () => #{delayed_conditional ? "window.__availPromise" : "Promise.resolve(true)"},
        configurable: true
      });
      navigator.credentials.get = (opts) => {
        const entry = { mediation: opts.mediation, aborted: false };
        window.__passkeyCalls.push(entry);
        return new Promise((resolve, reject) => {
          opts.signal?.addEventListener("abort", () => {
            entry.aborted = true;
            reject(new DOMException("Aborted", "AbortError"));
          });
          if (opts.mediation === "optional") {
            window.__rejectOptional = () => reject(new DOMException("Cancelled", "NotAllowedError"));
          }
          const bytes = new Uint8Array([1, 2, 3]).buffer;
          window.__usePasskey = () => resolve({
            type: "public-key",
            id: "AQID",
            rawId: bytes,
            response: { clientDataJSON: bytes, authenticatorData: bytes, signature: bytes, userHandle: bytes },
            getClientExtensionResults: () => ({}),
          });
        });
      };
    JS

    page.driver.browser.page.command("Page.addScriptToEvaluateOnNewDocument", source: script)["identifier"]
  end

  def wait_until
    page.document.synchronize do
      raise Capybara::ElementNotFound unless yield
    end
  end

  it "does not let a late conditional-mediation check abort an explicit passkey click" do
    script_id = install_webauthn_stub(delayed_conditional: true)
    begin
      visit auth_users_path

      click_button "Sign in with a passkey"
      expect(page).to have_button("Sign in with a passkey", disabled: true)
      wait_until { evaluate_script("window.__passkeyCalls.length") == 1 }

      # Late resolution of isConditionalMediationAvailable() must not abort the explicit request
      execute_script("window.__resolveAvail()")
      sleep 0.2

      calls_during = evaluate_script("window.__passkeyCalls")
      expect(calls_during).to eq([{ "mediation" => "optional", "aborted" => false }])

      # Cancelling the explicit prompt re-enables buttons and resumes conditional autofill
      execute_script("window.__rejectOptional()")
      expect(page).to have_button("Sign in with a passkey", disabled: false)
      wait_until { evaluate_script("window.__passkeyCalls.map(c => c.mediation)") == %w[optional conditional] }
    ensure
      page.driver.browser.page.command("Page.removeScriptToEvaluateOnNewDocument", identifier: script_id)
    end
  end

  # Announced by screen readers when it appears
  let(:passkey_message) { "[data-passkey-auth-target='error'][role='alert']" }

  def rate_limit_passkey_sign_in
    allow_any_instance_of(LoginsController).to receive(:passkey) do |controller|
      controller.render plain: "Retry later\n", status: :too_many_requests
    end
  end

  # Timers don't run while a laptop sleeps, so the clock is what counts
  def look_at_the_tab_again_after_eleven_minutes
    execute_script(<<~JS)
      const wokenAt = Date.now() + 11 * 60 * 1000;
      Date.now = () => wokenAt;
      document.dispatchEvent(new Event("visibilitychange"));
    JS
  end

  def start_explicit_passkey_request
    visit auth_users_path
    click_button "Sign in with a passkey"
    wait_until { evaluate_script("window.__passkeyCalls.some(c => c.mediation == 'optional')") }
  end

  # Browsers report a dismissed prompt, a timeout and a device with no passkey
  # the same way, and used to leave the page looking like nothing had happened.
  it "says so when the passkey prompt ends without a passkey, and hands focus back to the button" do
    script_id = install_webauthn_stub
    begin
      start_explicit_passkey_request
      expect(page).to have_no_css(passkey_message)

      execute_script("window.__rejectOptional()")

      expect(page).to have_css(passkey_message, text: "No passkey was used")
      expect(evaluate_script("document.activeElement.textContent.trim()")).to eq("Sign in with a passkey")
    ensure
      page.driver.browser.page.command("Page.removeScriptToEvaluateOnNewDocument", identifier: script_id)
    end
  end

  # Turbo renders nothing for a response that isn't HTML, such as a rate
  # limit's plain text, which used to leave every button disabled until a reload.
  it "gives the form back when the sign-in request is rate limited" do
    rate_limit_passkey_sign_in

    script_id = install_webauthn_stub
    begin
      start_explicit_passkey_request

      execute_script("window.__usePasskey()")

      expect(page).to have_css(passkey_message, text: "Too many passkey attempts")
      expect(page).to have_button("Sign in with a passkey", disabled: false)
      expect(page).to have_button("Continue", disabled: false)
      # Autofill is waiting again, on a new challenge
      wait_until { evaluate_script("window.__passkeyCalls.map(c => c.mediation)") == %w[conditional optional conditional] }
    ensure
      page.driver.browser.page.command("Page.removeScriptToEvaluateOnNewDocument", identifier: script_id)
    end
  end

  # A challenge lasts 15 minutes. Autofill waits on one for as long as the page
  # is open, so without this a tab left open ends in "your sign-in expired".
  it "swaps in a fresh challenge when a tab is looked at again after its challenge has gone stale" do
    script_id = install_webauthn_stub
    begin
      visit auth_users_path
      wait_until { evaluate_script("window.__passkeyCalls.length") == 1 }

      execute_script('document.dispatchEvent(new Event("visibilitychange"))')
      sleep 0.2
      expect(evaluate_script("window.__passkeyCalls.length")).to eq(1)

      look_at_the_tab_again_after_eleven_minutes

      wait_until do
        evaluate_script("window.__passkeyCalls") == [
          { "mediation" => "conditional", "aborted" => true },
          { "mediation" => "conditional", "aborted" => false },
        ]
      end
    ensure
      page.driver.browser.page.command("Page.removeScriptToEvaluateOnNewDocument", identifier: script_id)
    end
  end

  it "doesn't let a refresh abort a sign-in whose passkey was already used" do
    rate_limit_passkey_sign_in

    script_id = install_webauthn_stub
    begin
      visit auth_users_path
      wait_until { evaluate_script("window.__passkeyCalls.length") == 1 }

      # Fingerprinting waits for the browser to be idle; hold it there
      execute_script("window.requestIdleCallback = callback => { window.__finishFingerprint = callback }")
      execute_script("window.__usePasskey()")
      wait_until { evaluate_script("!!window.__finishFingerprint") }

      look_at_the_tab_again_after_eleven_minutes
      execute_script("window.__finishFingerprint()")

      # The request went through: this is its response
      expect(page).to have_css(passkey_message, text: "Too many passkey attempts")
      expect(page).to have_button("Continue", disabled: false)
    ensure
      page.driver.browser.page.command("Page.removeScriptToEvaluateOnNewDocument", identifier: script_id)
    end
  end

  it "brings autofill back when its first challenge couldn't be loaded" do
    script_id = install_webauthn_stub
    begin
      visit auth_users_path
      wait_until { evaluate_script("window.__passkeyCalls.length") == 1 }

      # Restart the controller offline, as a page that loaded without a connection
      execute_script(<<~JS)
        const form = document.querySelector("form[data-controller='passkey-auth']");
        const online = window.fetch;
        window.__failed = 0;
        window.fetch = () => { window.__failed++; return Promise.reject(new TypeError("Failed to fetch")) };
        window.__goOnline = () => { window.fetch = online };
        const parent = form.parentNode;
        const next = form.nextSibling;
        form.remove();
        setTimeout(() => parent.insertBefore(form, next), 50);
      JS
      wait_until { evaluate_script("window.__failed").positive? }

      execute_script('window.__goOnline(); setTimeout(() => document.dispatchEvent(new Event("visibilitychange")), 50)')

      wait_until { evaluate_script("window.__passkeyCalls.length") == 2 }
    ensure
      page.driver.browser.page.command("Page.removeScriptToEvaluateOnNewDocument", identifier: script_id)
    end
  end

  # Turbo restores the page as it was left, disabled buttons included.
  it "gives the form back when someone leaves mid-prompt and goes back" do
    script_id = install_webauthn_stub
    begin
      start_explicit_passkey_request
      expect(page).to have_button("Continue", disabled: true)

      click_link "Sign up"
      expect(page).to have_no_link("Sign up")
      page.go_back

      expect(page).to have_link("Sign up")
      expect(page).to have_button("Sign in with a passkey", disabled: false)
      expect(page).to have_button("Continue", disabled: false)
      expect(page).to have_no_css(passkey_message)
    ensure
      page.driver.browser.page.command("Page.removeScriptToEvaluateOnNewDocument", identifier: script_id)
    end
  end

  it "cancels conditional autofill when the user submits the email form" do
    script_id = install_webauthn_stub(delayed_conditional: false)
    begin
      visit auth_users_path
      wait_until { evaluate_script("window.__passkeyCalls.length") == 1 }
      expect(evaluate_script("window.__passkeyCalls[0]")).to eq({ "mediation" => "conditional", "aborted" => false })

      fill_in "email", with: "person@example.com"
      execute_script(<<~JS)
        const form = document.querySelector("form[data-controller='passkey-auth']");
        form.addEventListener("submit", e => e.preventDefault(), { once: true });
        form.dispatchEvent(new Event("submit", { bubbles: true, cancelable: true }));
      JS

      wait_until { evaluate_script("window.__passkeyCalls[0].aborted") == true }
    ensure
      page.driver.browser.page.command("Page.removeScriptToEvaluateOnNewDocument", identifier: script_id)
    end
  end

  it "hides the passkey button when PublicKeyCredential is unavailable" do
    script_id = page.driver.browser.page.command(
      "Page.addScriptToEvaluateOnNewDocument",
      source: "Object.defineProperty(window, 'PublicKeyCredential', { value: undefined, configurable: true });"
    )["identifier"]
    begin
      visit auth_users_path

      expect(page).to have_no_button("Sign in with a passkey")
      expect(page).to have_button("Continue")
    ensure
      page.driver.browser.page.command("Page.removeScriptToEvaluateOnNewDocument", identifier: script_id)
    end
  end

  it "disables security key registration for admins viewing another user's security page" do
    owner = create(:user, phone_number: "+18556254225")
    admin = create(:user, :make_admin, phone_number: "+18556254225")

    sign_in(owner)
    visit security_user_path(owner)
    expect(page).to have_css("#security-keys button:not([disabled])[data-modal='webauthn_register']")
    expect(page).to have_css("#webauthn_register", visible: :all)

    sign_in(admin)
    visit security_user_path(owner)
    expect(page).to have_css("#security-keys button[disabled]:not([data-modal])")
    expect(page).to have_no_css("#webauthn_register", visible: :all)
  end

  it "says to delete and re-add a key that's already set up but isn't offered at sign-in" do
    user = create(:user, phone_number: "+18556254225")
    sign_in(user)
    visit security_user_path(user)
    execute_script(<<~JS)
      navigator.credentials.create = () => Promise.reject(new DOMException("Excluded", "InvalidStateError"));
    JS

    find("#security-keys button[data-modal='webauthn_register']").click
    within("#webauthn_register") do
      fill_in "name", with: "YubiKey"
      click_button "Next"

      expect(page).to have_css(".flash.error", text: /already set up on your account\..*delete it.*add it again/)
      expect(page).to have_button("Next", disabled: false)
    end

    # The browser's refusal is logged too, which would otherwise fail the spec
    wait_until { @console_errors.reject! { |error| error.start_with?("InvalidStateError") } }
  end
end
