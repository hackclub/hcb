# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Choosing how to sign in", type: :system do
  let(:user) { create(:user, full_name: "Fiona Hackworth", phone_number: "+18556254225").tap(&:create_totp!) }

  def choose_method
    visit auth_users_path
    fill_in "email", with: user.email
    click_button "Continue"
    click_link "Sign in another way"
    expect(page).to have_text("How would you like to sign in?")
  end

  def add_passkey
    user.webauthn_credentials.create!(webauthn_id: "AQID", name: "Key", public_key: "x", sign_count: 0, authenticator_type: :platform)
  end

  it "goes straight to the method you press" do
    choose_method
    expect(page).to have_no_button("Continue")

    click_button "TOTP"
    expect(page).to have_field("code")

    click_link "Sign in another way"
    click_button "Email code"
    expect(page).to have_field("login_code")
  end

  it "only opens the passkey prompt from its own button, and gives every method back if it's cancelled" do
    add_passkey
    choose_method
    execute_script(<<~JS)
      window.__prompts = 0;
      navigator.credentials.get = () => new Promise((_, reject) => {
        window.__prompts++;
        window.__cancel = () => reject(new DOMException("Cancelled", "NotAllowedError"));
      });
    JS

    click_button "Passkey or security key"
    expect(page).to have_button("Email code", disabled: true)
    page.document.synchronize { raise Capybara::ElementNotFound unless evaluate_script("!!window.__cancel") }
    execute_script("window.__cancel()")

    expect(page).to have_text("Passkey or security key authentication failed.")
    expect(page).to have_button("Passkey or security key", disabled: false)
    # The controller logs the cancelled prompt, which would otherwise fail the spec
    page.document.synchronize { raise Capybara::ElementNotFound unless @console_errors.reject! { |error| error.start_with?("NotAllowedError") } }

    click_button "Email code"
    expect(page).to have_field("login_code")
    expect(evaluate_script("window.__prompts")).to eq(1)
  end

  it "still goes on to the passkey step when its options can't be loaded" do
    add_passkey
    choose_method
    allow_any_instance_of(UsersController).to receive(:webauthn_options) { |controller| controller.head :not_found }

    click_button "Passkey or security key"
    expect(page).to have_current_path(/security_key/)
  end
end
