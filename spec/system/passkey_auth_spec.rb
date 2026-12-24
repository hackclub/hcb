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
end
