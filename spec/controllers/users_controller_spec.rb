# frozen_string_literal: true

require "rails_helper"

RSpec.describe UsersController do
  include SessionSupport
  include TwilioSupport
  include WebAuthnSupport

  describe "#impersonate" do
    it "allows admins to switch to an impersonated session" do
      freeze_time do
        admin_user = create(:user, :make_admin, full_name: "Admin User")
        impersonated_user = create(:user, full_name: "Impersonated User")

        initial_session = create_session(admin_user, verified: true)

        # This is a normal session which should last for the user's session_validity_preference
        expect(initial_session.expiration_at).to eq(admin_user.session_validity_preference.seconds.from_now)

        post(:impersonate, params: { id: impersonated_user.id })
        expect(response).to redirect_to(root_path)
        expect(flash[:info]).to eq("You're now impersonating Impersonated User.")

        new_session = current_session!
        expect(new_session.id).not_to eq(initial_session.id) # make sure the session was replaced
        expect(new_session.user_id).to eq(impersonated_user.id)
        expect(new_session.impersonated_by_id).to eq(admin_user.id)
        expect(new_session.expiration_at).to eq(1.hour.from_now) # make sure we capped the session length
      end
    end

    it "allows admins to impersonate unverified accounts and mirrors the target's verification" do
      admin_user = create(:user, :make_admin)
      impersonated_user = create(:user, verified: false, creation_method: :first_robotics_form)

      create_session(admin_user, verified: true)

      post(:impersonate, params: { id: impersonated_user.id })
      expect(response).to redirect_to(root_path)

      new_session = current_session!
      expect(new_session.user_id).to eq(impersonated_user.id)
      expect(new_session.impersonated_by_id).to eq(admin_user.id)
      # Mirror the target's view: the admin sees what an unverified user sees,
      # i.e. an unverified session.
      expect(new_session.verified).to be(false)
    end

    it "allows admins to impersonate locked accounts" do
      admin_user = create(:user, :make_admin)
      impersonated_user = create(:user, full_name: "Impersonated User")
      impersonated_user.lock!

      create_session(admin_user, verified: true)

      post(:impersonate, params: { id: impersonated_user.id })
      expect(response).to redirect_to(root_path)
      expect(flash[:info]).to eq("You're now impersonating Impersonated User.")

      new_session = current_session!
      expect(new_session.user_id).to eq(impersonated_user.id)
      expect(new_session.impersonated_by_id).to eq(admin_user.id)
    end
  end

  describe "#suppress_card_locking" do
    it "lets an admin suppress card locking for a user" do
      freeze_time do
        admin_user = create(:user, :make_admin)
        user = create(:user)
        create_session(admin_user, verified: true)

        expect(User::UpdateCardLockingJob).to receive(:perform_later).with(user:)

        post(:suppress_card_locking, params: { id: user.id, hours: 48 })

        expect(response).to redirect_to(admin_user_path(user))
        expect(flash[:success]).to eq("Card locking suppressed for 48h.")
        expect(user.reload.card_locking_suppressed_until).to eq(48.hours.from_now)
      end
    end

    it "forbids a non-admin from suppressing card locking" do
      requester = create(:user)
      user = create(:user)
      create_session(requester, verified: true)

      expect(User::UpdateCardLockingJob).not_to receive(:perform_later)

      post(:suppress_card_locking, params: { id: user.id, hours: 48 })

      expect(flash[:error]).to eq("You are not authorized to perform this action.")
      expect(user.reload.card_locking_suppressed_until).to be_nil
    end
  end

  describe "#edit_payout with an incomplete payout method" do
    render_views

    it "flags the method and offers a form for just the missing date of birth" do
      user = create(:user)
      payout_method = user.personal_legal_entity.payout_methods.create!(default: true, details: create(:wise_transfer_payout_method_details))
      payout_method.details.update!(recipient_birthday: nil)
      create_session(user, verified: true)

      get(:edit_payout)

      body = Nokogiri::HTML5(response.body)
      form = body.at_css("form[action='#{complete_details_payout_method_path(payout_method)}']")
      expect(body.css(".payout-methods__row .badge").map(&:text)).to include("Incomplete")
      expect(response.body).to include("missing the recipient&#39;s date of birth")
      expect(form.css("input[name^='payout_method_details']").map { |input| input["name"] }).to eq(["payout_method_details[recipient_birthday]"])
    end

    it "points every date of birth label at the month box in its own form" do
      user = create(:user)
      payout_method = user.personal_legal_entity.payout_methods.create!(default: true, details: create(:wise_transfer_payout_method_details))
      payout_method.details.update!(recipient_birthday: nil)
      create_session(user, verified: true)

      get(:edit_payout)

      body = Nokogiri::HTML5(response.body)
      complete_details_form = body.at_css("form[action='#{complete_details_payout_method_path(payout_method)}']")
      labels = body.css("label").select { |label| label.text.squish == "Recipient's date of birth" }
      # The complete details form, plus the Edit and Add method forms' copy for each currency
      expect(labels.size).to be > 1
      expect(labels).to include(complete_details_form.at_css("label"))
      labels.each do |label|
        target = label.ancestors("form").first.at_css("[id='#{label["for"]}']")
        expect(target&.[]("data-segmented-data-input-target")).to eq("month"), "label for=#{label["for"].inspect} doesn't point at a month box"
      end
    end
  end

  describe "#edit phone number label" do
    render_views

    it "points the label at the visible phone input in settings" do
      user = create(:user)
      create_session(user, verified: true)

      get(:edit)

      body = Nokogiri::HTML5(response.body)
      expect(body.at_css("label[for='phone_raw']").text.squish).to eq("Mobile phone number")
      expect(body.at_css("input#phone_raw[type='tel']")).to be_present
    end

    it "points the label at the visible phone input during onboarding" do
      user = create(:user)
      user.update_column(:full_name, nil)
      create_session(user, verified: true)

      get(:edit)

      body = Nokogiri::HTML5(response.body)
      expect(body.at_css("label[for='phone_raw']").text.squish).to eq("Mobile phone number")
      expect(body.at_css("input#phone_raw[type='tel']")).to be_present
    end
  end

  describe "#clear_card_locking_suppression" do
    it "lets an admin clear a suppression early" do
      admin_user = create(:user, :make_admin)
      user = create(:user, card_locking_suppressed_until: 5.hours.from_now)
      create_session(admin_user, verified: true)

      expect(User::UpdateCardLockingJob).to receive(:perform_later).with(user:)

      delete(:clear_card_locking_suppression, params: { id: user.id })

      expect(response).to redirect_to(admin_user_path(user))
      expect(flash[:success]).to eq("Card locking suppression cleared.")
      expect(user.reload.card_locking_suppressed_until).to be_nil
    end

    it "forbids a non-admin from clearing a suppression" do
      requester = create(:user)
      suppressed_until = 5.hours.from_now
      user = create(:user, card_locking_suppressed_until: suppressed_until)
      create_session(requester, verified: true)

      expect(User::UpdateCardLockingJob).not_to receive(:perform_later)

      delete(:clear_card_locking_suppression, params: { id: user.id })

      expect(flash[:error]).to eq("You are not authorized to perform this action.")
      expect(user.reload.card_locking_suppressed_until).to be_within(1.second).of(suppressed_until)
    end
  end

  describe "#edit_admin card locking control" do
    render_views

    it "renders the suppress-card-locking control for an admin" do
      admin_user = create(:user, :make_admin)
      user = create(:user)
      create_session(admin_user, verified: true)

      get(:edit_admin, params: { id: user.id })

      expect(response.body).to include(suppress_card_locking_user_path(user))
    end

    it "only offers to clear a suppression while one is active" do
      admin_user = create(:user, :make_admin)
      user = create(:user)
      create_session(admin_user, verified: true)

      get(:edit_admin, params: { id: user.id })
      expect(response.body).not_to include(card_locking_suppression_user_path(user))

      user.update!(card_locking_suppressed_until: 5.hours.from_now)

      get(:edit_admin, params: { id: user.id })
      expect(response.body).to include(card_locking_suppression_user_path(user))
    end

    it "hides the suppress and clear controls from a non-admin auditor" do
      auditor = create(:user, :make_auditor)
      user = create(:user, card_locking_suppressed_until: 5.hours.from_now)
      create_session(auditor, verified: true)

      get(:edit_admin, params: { id: user.id })

      # Positive assertions so the negative one is meaningful: the auditor does
      # reach the page and see the card-locking status, just not the admin form.
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Cards are currently")
      expect(response.body).not_to include(suppress_card_locking_user_path(user))
      expect(response.body).not_to include(card_locking_suppression_user_path(user))
    end

    it "shows the current lock and suppression state" do
      admin_user = create(:user, :make_admin)
      user = create(:user, cards_locked: true, card_locking_suppressed_until: 5.hours.from_now)
      create_session(admin_user, verified: true)

      get(:edit_admin, params: { id: user.id })

      expect(response.body).to include("locked")
      expect(response.body).to include("Card locking is suppressed until")
    end
  end

  describe "#edit_admin superadmin settings" do
    render_views

    let(:superadmin) { create(:user, access_level: :superadmin) }
    let(:user) { create(:user) }

    it "shows a superadmin the access level and transfer limit forms" do
      create_session(superadmin, verified: true)

      get(:edit_admin, params: { id: user.id })

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("user[access_level]")
      expect(response.body).to include(update_admin_transfer_limit_user_path(user))
    end

    it "hides them from an admin impersonating a superadmin" do
      create_session(superadmin, verified: true).update!(impersonated_by: create(:user, :make_admin))

      get(:edit_admin, params: { id: user.id })

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Admin transfer limit")
      expect(response.body).not_to include("user[access_level]")
      expect(response.body).not_to include(update_admin_transfer_limit_user_path(user))
    end
  end

  describe "#edit_security" do
    render_views

    it "renders each two-factor method with its current state" do
      user = create(:user)
      create_session(user, verified: true)
      User::Totp.create!(user:, aasm_state: "verified")
      WebauthnCredential.create!(user:, name: "YubiKey 5C", authenticator_type: :cross_platform, public_key: "pk", sign_count: 0, webauthn_id: "abc")
      user.generate_backup_codes!
      user.activate_backup_codes!

      get(:edit_security, params: { id: user.id })

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Two-factor authentication")
      expect(response.body).to include(user_disable_totp_path(user))
      expect(response.body).to include("YubiKey 5C")
      expect(response.body).to include(user_disable_backup_codes_path(user))
      expect(response.body).to include("Sign me out after")
    end

    it "renders the empty states before anything is set up" do
      user = create(:user)
      create_session(user, verified: true)

      get(:edit_security, params: { id: user.id })

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(user_generate_totp_path(user))
      expect(response.body).to include("Sign in with your fingerprint, face, or a hardware security key.")
      expect(response.body).to include(user_generate_backup_codes_path(user))
      expect(response.body).not_to include(user_disable_backup_codes_path(user))
      page = Nokogiri::HTML5(response.body)
      button = page.at_css("#security-keys button")
      expect(button["disabled"]).to be_nil
      expect(button["data-modal"]).to eq("webauthn_register")
      expect(page.at_css("#webauthn_register")).to be_present
    end

    it "disables security key registration when an admin views another user's security page" do
      target_user = create(:user)
      admin = create(:user, :make_admin)
      create_session(admin, verified: true)

      get(:edit_security, params: { id: target_user.id })

      expect(response).to have_http_status(:ok)
      page = Nokogiri::HTML5(response.body)
      button = page.at_css("#security-keys button")
      expect(button["disabled"]).not_to be_nil
      expect(button["data-modal"]).to be_nil
      expect(page.at_css("#webauthn_register")).to be_nil
    end
  end

  describe "#edit_security while impersonating" do
    render_views

    it "disables security key registration" do
      user = create(:user)
      create_session(user, verified: true).update!(impersonated_by: create(:user, :make_admin))

      get(:edit_security, params: { id: user.id })

      page = Nokogiri::HTML5(response.body)
      expect(page.at_css("#security-keys button")["disabled"]).not_to be_nil
      expect(page.at_css("#webauthn_register")).to be_nil
    end
  end

  describe "#edit_integrations" do
    render_views

    it "shows the MCP server URL and links to the setup guide" do
      user = create(:user)
      create_session(user, verified: true)

      get(:edit_integrations, params: { id: user.id })
      page = Nokogiri::HTML5(response.body)
      guide_url = "https://help.hcb.hackclub.com/en/articles/19098606-how-do-i-connect-my-ai-assistant-to-hcb"

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("HCB MCP server")
      expect(page.at_css("#mcp_server_url")["value"]).to eq(mcp_url)
      expect(page.at_css("a[href='#{guide_url}']")).to be_present
    end

    it "shows the API card above the MCP card, without an organization's API ID" do
      user = create(:user)
      create_session(user, verified: true)

      get(:edit_integrations, params: { id: user.id })
      page = Nokogiri::HTML5(response.body)
      headings = page.css(".card__banner h3").map(&:text)

      expect(headings.index("HCB API")).to be < headings.index("HCB MCP server")
      expect(page.at_css("a[href='#{docs_api_index_path}']")).to be_present
      expect(page.at_css("#organization_id")).to be_nil
    end
  end

  describe "#admin_details_emails" do
    render_views

    it "lists the emails sent to the user, newest first, for an auditor" do
      auditor = create(:user, :make_auditor)
      user = create(:user)
      # Insertion order deliberately differs from `sent_at desc`.
      older = Ahoy::Message.create!(user:, to: user.email, subject: "Older email", mailer: "ReceiptMailer#reminder", sent_at: 2.days.ago)
      newer = Ahoy::Message.create!(user:, to: user.email, subject: "Newer email", mailer: "ReceiptMailer#reminder", sent_at: 1.hour.ago)
      Ahoy::Message.create!(user: create(:user), subject: "Someone else's email", sent_at: 1.minute.ago)
      create_session(auditor, verified: true)

      get(:admin_details_emails, params: { id: user.id })

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Newer email", "Older email")
      expect(response.body).not_to include("Someone else's email")
      expect(response.body.scan(/data-modal="message_(\d+)"/).flatten.map(&:to_i)).to eq([newer.id, older.id])
      expect(response.body).to include(emails_admin_index_path(user_id: user.id))
    end

    [false, true].each do |redesign|
      it "escapes the user's name in the modal title with the redesign #{redesign ? "on" : "off"}" do
        auditor = create(:user, :make_auditor)
        redesign ? Flipper.enable(Admin::SidebarLayout::FLAG, auditor) : Flipper.disable(Admin::SidebarLayout::FLAG)
        user = create(:user, full_name: nil, email: %("<img src=//example.com/t.gif>"@example.org))
        message = Ahoy::Message.create!(user:, to: user.email, subject: "Login code", sent_at: 1.hour.ago)
        create_session(auditor, verified: true)

        get(:admin_details_emails, params: { id: user.id })

        expect(response).to have_http_status(:ok)
        page = Nokogiri::HTML5(response.body)
        expect(page.at_css("#message_#{message.id}_title").text).to eq(%(Email to "<img src=//example.com/t.gif>"))
        expect(page.css("img[src*='example.com/t.gif']")).to be_empty
      end
    end

    it "shows a blank slate when no emails have been sent" do
      auditor = create(:user, :make_auditor)
      user = create(:user)
      create_session(auditor, verified: true)

      get(:admin_details_emails, params: { id: user.id })

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("No emails sent")
    end

    it "is not available to regular users" do
      user = create(:user)
      other = create(:user)
      create_session(user, verified: true)

      get(:admin_details_emails, params: { id: other.id })

      expect(response).not_to have_http_status(:ok)
    end
  end

  describe "#audit_log", versioning: true do
    render_views

    it "lists the user's PaperTrail changes with who made them, for an auditor" do
      auditor = create(:user, :make_auditor)
      user = create(:user, full_name: "Old Name")
      PaperTrail.request(whodunnit: auditor.id) { user.update!(full_name: "New Name", birthday: Date.new(2008, 1, 1)) }
      create_session(auditor, verified: true)

      get(:audit_log, params: { id: user.id })

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Full name", "Old Name", "New Name")
      # Encrypted columns are tracked but their ciphertext is never shown.
      expect(response.body).to include("Birthday", "changed (encrypted)")
      expect(response.body).not_to include("birthday_ciphertext", user.birthday_ciphertext)
    end

    it "is not available to regular users" do
      user = create(:user)
      other = create(:user)
      create_session(user, verified: true)

      get(:audit_log, params: { id: other.id })

      expect(response).not_to have_http_status(:ok)
    end
  end

  describe "#edit_address reset to default address button" do
    render_views

    it "shows the reset button when the billing address differs from the default" do
      user = create(:user)
      create(:stripe_cardholder, user:, stripe_id: "ich_#{SecureRandom.hex(8)}", stripe_billing_address_line1: "123 Fake St")
      create_session(user, verified: true)

      get(:edit_address, params: { id: user.id })

      expect(response.body).to include("Reset to default address")
    end

    it "hides the reset button when the billing address already matches the default" do
      user = create(:user)
      create(:stripe_cardholder, user:, stripe_id: "ich_#{SecureRandom.hex(8)}")
      create_session(user, verified: true)

      get(:edit_address, params: { id: user.id })

      expect(response.body).not_to include("Reset to default address")
    end
  end

  describe "#edit_address US-only notice" do
    render_views

    it "tells the user that only US billing addresses are supported and only offers the US" do
      user = create(:user)
      create(:stripe_cardholder, user:, stripe_id: "ich_#{SecureRandom.hex(8)}")
      create_session(user, verified: true)

      get(:edit_address, params: { id: user.id })

      expect(response.body).to include("We only support US billing addresses")

      page = Nokogiri::HTML5(response.body)
      country = page.at_css("select[name='user[stripe_cardholder_attributes][stripe_billing_address_country]']")
      expect(country.css("option").map { |o| o["value"] }.compact_blank).to eq(["US"])
    end
  end

  describe "#reset_billing_address" do
    it "lets a user reset their own billing address to the default" do
      user = create(:user)
      cardholder = create(:stripe_cardholder, user:, stripe_id: "ich_#{SecureRandom.hex(8)}", stripe_billing_address_line1: "123 Fake St", stripe_billing_address_city: "Faketown")
      create_session(user, verified: true)

      expect(StripeService::Issuing::Cardholder).to receive(:update)

      post(:reset_billing_address, params: { id: user.id })

      expect(response).to redirect_to(address_user_path(user))
      expect(flash[:success]).to eq("Reset your billing address to HCB's default address.")
      cardholder.reload
      expect(cardholder.stripe_billing_address_line1).to eq(StripeCardholder::DEFAULT_BILLING_ADDRESS[:line1])
      expect(cardholder.stripe_billing_address_city).to eq(StripeCardholder::DEFAULT_BILLING_ADDRESS[:city])
    end

    it "lets an admin reset another user's billing address" do
      admin_user = create(:user, :make_admin)
      user = create(:user)
      cardholder = create(:stripe_cardholder, user:, stripe_id: "ich_#{SecureRandom.hex(8)}", stripe_billing_address_line1: "123 Fake St")
      create_session(admin_user, verified: true)

      expect(StripeService::Issuing::Cardholder).to receive(:update)

      post(:reset_billing_address, params: { id: user.id })

      expect(response).to redirect_to(address_user_path(user))
      expect(cardholder.reload.stripe_billing_address_line1).to eq(StripeCardholder::DEFAULT_BILLING_ADDRESS[:line1])
    end

    it "forbids a non-admin from resetting another user's billing address" do
      requester = create(:user)
      user = create(:user)
      cardholder = create(:stripe_cardholder, user:, stripe_id: "ich_#{SecureRandom.hex(8)}", stripe_billing_address_line1: "123 Fake St")
      create_session(requester, verified: true)

      post(:reset_billing_address, params: { id: user.id })

      expect(flash[:error]).to eq("You are not authorized to perform this action.")
      expect(cardholder.reload.stripe_billing_address_line1).to eq("123 Fake St")
    end
  end

  describe "#update" do
    render_views

    it "requires sudo mode in order to change 2fa settings" do
      user = create(:user, phone_number: "+18556254225")
      user.update!(phone_number_verified: true)
      user.update!(use_two_factor_authentication: true)
      Flipper.enable(:sudo_mode_2015_07_21, user)
      stub_twilio_sms_verification(phone_number: user.phone_number, code: "123456")
      create_session(user, verified: true)

      travel_to(3.hours.from_now)

      patch(
        :update,
        params: {
          id: user.id,
          user: { use_two_factor_authentication: false }
        }
      )

      expect(response).to have_http_status(:unauthorized)
      expect(response.body).to include("Confirm Access")
      expect(user.reload.use_two_factor_authentication).to eq(true)

      patch(
        :update,
        params: {
          id: user.id,
          user: { use_two_factor_authentication: false },
          _sudo: {
            submit_method: "sms",
            login_code: "123456",
            login_id: user.logins.last.hashid,
          }
        }
      )

      expect(response).to have_http_status(:found)
      expect(user.reload.use_two_factor_authentication).to eq(false)
    end

    it "lets admins allow a passkey to count as both factors" do
      user = create(:user, :make_admin)
      create_session(user, verified: true)

      get(:edit_security, params: { id: user.id })
      expect(response.body).to include("user[use_passkey_as_both_factors]")

      patch(:update, params: { id: user.id, user: { use_passkey_as_both_factors: true } })
      expect(user.reload.use_passkey_as_both_factors).to eq(true)
    end

    it "flags only the passkeys that still need a second method" do
      user = create(:user)
      new_key = create_webauthn_credential(user:)
      user.update!(use_two_factor_authentication: true)
      create_session(user, verified: true)
      flag = "Needs a second method"

      get(:edit_security, params: { id: user.id })
      expect(response.body).not_to include(flag)

      user.update!(use_passkey_as_both_factors: true)
      get(:edit_security, params: { id: user.id })
      expect(response.body).to include(flag)

      new_key.update!(trusted_as_both_factors_at: Time.current)
      get(:edit_security, params: { id: user.id })
      expect(response.body).not_to include(flag)
    end

    [true, false].each do |allowed|
      it "requires sudo mode in order to #{allowed ? "let" : "stop letting"} a passkey count as both factors" do
        user = create(:user, use_passkey_as_both_factors: !allowed)
        Flipper.enable(:sudo_mode_2015_07_21, user)
        create_session(user, verified: true)

        travel_to(3.hours.from_now)

        patch(:update, params: { id: user.id, user: { use_passkey_as_both_factors: allowed } })

        expect(response).to have_http_status(:unauthorized)
        expect(user.reload.use_passkey_as_both_factors).to eq(!allowed)
      end
    end

    it "rejects a blank passkey setting instead of raising" do
      user = create(:user)
      create_session(user, verified: true)

      patch(:update, params: { id: user.id, user: { use_passkey_as_both_factors: "" } })

      expect(response).to have_http_status(:unprocessable_content)
      expect(user.reload.use_passkey_as_both_factors).to eq(false)
    end

    it "does not require sudo mode unless the feature flag is enabled" do
      user = create(:user, phone_number: "+18556254225")
      user.update!(phone_number_verified: true)
      user.update!(use_two_factor_authentication: true)
      Flipper.disable(:sudo_mode_2015_07_21, user)
      create_session(user, verified: true)

      travel_to(3.hours.from_now)

      patch(
        :update,
        params: {
          id: user.id,
          user: { use_two_factor_authentication: false }
        }
      )

      expect(response).to have_http_status(:found)
      expect(user.reload.use_two_factor_authentication).to eq(false)
    end

    it "saves the chosen payout method as the user's default legal entity payout method" do
      user = create(:user)
      create_session(user, verified: true)

      patch(
        :update,
        params: {
          id: user.id,
          user: {
            payout_method_type: "LegalEntity::PayoutMethod::AchTransfer",
            payout_method_attributes: {
              account_number: "12345678",
              routing_number: "021000021"
            }
          }
        }
      )

      expect(response).to have_http_status(:found)
      default = user.reload.default_payout_method
      expect(default).to be_present
      expect(default).to be_default
      expect(default.details).to be_a(LegalEntity::PayoutMethod::AchTransfer)
      expect(default.details.routing_number).to eq("021000021")
    end

    it "does not allow saving an unsupported payout method" do
      reason = "Checks are paused in tests."
      stub_const(
        "LegalEntity::PayoutMethod::UNSUPPORTED_METHODS",
        {
          LegalEntity::PayoutMethod::Check => {
            status_badge: "Unavailable",
            reason:
          },
        }
      )

      user = create(:user)
      create_session(user, verified: true)

      patch(
        :update,
        params: {
          id: user.id,
          user: {
            payout_method_type: "LegalEntity::PayoutMethod::Check",
            payout_method_attributes: {
              address_line1: "1 Main St",
              address_city: "New York",
              address_state: "NY",
              address_postal_code: "10001"
            }
          }
        }
      )

      expect(response).to have_http_status(:unprocessable_content)
      expect(flash.to_h["error"]).to include(reason)
      expect(user.reload.default_payout_method).to be_nil
    end

    it "lets an admin bypass phone number verification for a user" do
      admin_user = create(:user, :make_admin)
      user = create(:user, phone_number: "+18556254225")
      create_session(admin_user, verified: true)

      patch(:update, params: { id: user.id, user: { phone_number_verification_bypassed: "1" } })

      user.reload
      expect(user.phone_number_verification_bypassed).to eq(true)
      expect(user.phone_number_verified).to eq(false)
      expect(user.phone_number_verified_or_bypassed?).to eq(true)
    end

    it "does not let a non-admin bypass phone number verification for themselves" do
      user = create(:user, phone_number: "+18556254225")
      create_session(user, verified: true)

      patch(:update, params: { id: user.id, user: { phone_number_verification_bypassed: "1" } })

      expect(user.reload.phone_number_verification_bypassed).to eq(false)
    end

    it "keeps a locked account locked when an admin saves a form without the lock field" do
      user = create(:user, locked_at: 1.day.ago)
      create_session(create(:user, :make_admin), verified: true)

      patch(:update, params: { id: user.id, user: { preferred_name: "Orpheus" } })

      expect(user.reload.preferred_name).to eq("Orpheus")
      expect(user).to be_locked
    end

    it "lets an admin edit a locked admin's other settings without touching the lock" do
      locked_admin = create(:user, :make_admin, locked_at: 1.day.ago)
      create_session(create(:user, :make_admin), verified: true)

      patch(:update, params: { id: locked_admin.id, user: { preferred_name: "Orpheus" } })

      expect(flash[:error]).to be_nil
      expect(locked_admin.reload.preferred_name).to eq("Orpheus")
      expect(locked_admin).to be_locked
    end

    it "unlocks an account when an admin unticks the lock field" do
      user = create(:user, locked_at: 1.day.ago)
      create_session(create(:user, :make_admin), verified: true)

      patch(:update, params: { id: user.id, user: { locked: "0" } })

      expect(user.reload).not_to be_locked
    end

    it "locks an account when an admin ticks the lock field" do
      user = create(:user)
      create_session(create(:user, :make_admin), verified: true)

      patch(:update, params: { id: user.id, user: { locked: "1" } })

      expect(user.reload).to be_locked
    end

    it "does not let a non-superadmin unlock a locked admin" do
      locked_admin = create(:user, :make_admin, locked_at: 1.day.ago)
      create_session(create(:user, :make_admin), verified: true)

      patch(:update, params: { id: locked_admin.id, user: { locked: "0" } })

      expect(flash[:error]).to eq("Only superadmins can lock or unlock admins.")
      expect(locked_admin.reload).to be_locked
    end

    it "does not let a regular user pretend not to be an admin" do
      user = create(:user)
      create_session(user, verified: true)

      patch(:update, params: { id: user.id, user: { pretend_is_not_admin: "1" } })

      expect(user.reload.pretend_is_not_admin).to eq(false)
    end

    it "lets an auditor pretend not to be an admin" do
      auditor = create(:user, access_level: :auditor)
      create_session(auditor, verified: true)

      patch(:update, params: { id: auditor.id, user: { pretend_is_not_admin: "1" } })

      expect(auditor.reload.pretend_is_not_admin).to eq(true)
    end

    it "does not let an admin make another user pretend not to be an admin" do
      admin_user = create(:user, :make_admin)
      user = create(:user, access_level: :auditor)
      create_session(admin_user, verified: true)

      patch(:update, params: { id: user.id, user: { pretend_is_not_admin: "1" } })

      expect(user.reload.pretend_is_not_admin).to eq(false)
    end

    it "lets an admin who is pretending not to be one switch it back off" do
      admin_user = create(:user, :make_admin, pretend_is_not_admin: true)
      create_session(admin_user, verified: true)

      patch(:update, params: { id: admin_user.id, user: { pretend_is_not_admin: "0" } })

      expect(admin_user.reload.pretend_is_not_admin).to eq(false)
    end

    it "lets a superadmin change someone's access level" do
      superadmin = create(:user, access_level: :superadmin)
      user = create(:user)
      create_session(superadmin, verified: true)

      patch(:update, params: { id: user.id, user: { access_level: "auditor" } })

      expect(user.reload.access_level).to eq("auditor")
    end

    it "does not let an admin impersonating a superadmin change someone's access level" do
      superadmin = create(:user, access_level: :superadmin)
      user = create(:user)
      create_session(superadmin, verified: true).update!(impersonated_by: create(:user, :make_admin))

      patch(:update, params: { id: user.id, user: { access_level: "auditor" } })

      expect(user.reload.access_level).to eq("user")
    end
  end

  describe "settings access for unverified users" do
    def sign_in_unverified
      user = create(:user, verified: false)
      user_session = User::Session.create!(
        user:,
        verified: false,
        session_token: SecureRandom.urlsafe_base64,
        expiration_at: 7.days.from_now,
      )
      cookies.encrypted[:session_token] = {
        value: user_session.session_token,
        expires: User::Session::MAX_SESSION_DURATION.from_now,
        httponly: true,
      }
      user_session
    end

    settings_actions = %i[
      edit
      edit_address
      edit_payout
      edit_featurepreviews
      edit_security
      edit_notifications
      edit_integrations
      edit_admin
    ]

    settings_actions.each do |action|
      it "redirects ##{action} to the auth page" do
        sign_in_unverified

        get(action)

        expect(response).to redirect_to(/\/users\/auth/)
      end
    end
  end

  describe "#update activity feed", versioning: true do
    around do |example|
      PublicActivity.with_tracking { example.run }
    end

    def activities(key)
      PublicActivity::Activity.where(key:)
    end

    context "when a user changes their own details" do
      let(:user) { create(:user, email: "old@example.com", phone_number: "+18556254225") }

      before { create_session(user, verified: true) }

      it "credits the user with their phone number change" do
        patch(:update, params: { id: user.id, user: { phone_number: "+14155550123" } })

        expect(user.reload.phone_number).to eq("+14155550123")
        activity = activities("user.phone_changed").sole
        expect(activity.owner).to eq(user)
        expect(activity.recipient).to eq(user)
        expect(activity.parameters).to eq("change" => "changed", "last_four" => "0123")
      end

      it "logs removing their phone number" do
        patch(:update, params: { id: user.id, user: { phone_number: "" } })

        expect(user.reload.phone_number).to be_blank
        expect(activities("user.phone_changed").sole.parameters).to eq("change" => "removed")
      end

      it "logs nothing when the form is saved with the same number" do
        patch(:update, params: { id: user.id, user: { phone_number: "+18556254225", full_name: "New Name" } })

        expect(user.reload.full_name).to eq("New Name")
        expect(activities("user.phone_changed")).to be_empty
      end

      it "logs nothing when a phone change is rate limited" do
        # Setting the number at signup already counts towards the limit of two.
        patch(:update, params: { id: user.id, user: { phone_number: "+14155550123" } })
        patch(:update, params: { id: user.id, user: { phone_number: "+14155550124" } })

        expect(flash[:error]).to eq("You're updating your phone number too quickly. Contact support at hcb@hackclub.com.")
        expect(user.reload.phone_number).to eq("+14155550123")
        expect(activities("user.phone_changed").sole.parameters["last_four"]).to eq("0123")
      end

      it "logs only a request when they ask to change their email" do
        patch(:update, params: { id: user.id, user: { email: "new@example.org" } })

        expect(user.reload.email).to eq("old@example.com")
        activity = activities("user_email_update.requested").sole
        expect(activity.owner).to eq(user)
        expect(activity.recipient).to eq(user)
        expect(activities("user_email_update.confirmed")).to be_empty
      end
    end

    context "when an admin changes someone else's details" do
      let(:admin) { create(:user, :make_admin) }
      let(:user) { create(:user, email: "old@example.com", phone_number: "+18556254225") }

      before { create_session(admin, verified: true) }

      it "credits the admin with the phone number change" do
        patch(:update, params: { id: user.id, user: { phone_number: "+14155550123" } })

        expect(user.reload.phone_number).to eq("+14155550123")
        activity = activities("user.phone_changed").sole
        expect(activity.owner).to eq(admin)
        expect(activity.recipient).to eq(user)
        expect(PublicActivity::Activity.for_user(user)).to include(activity)
      end

      it "credits the admin with adding a phone number" do
        user.update_column(:phone_number, nil)

        patch(:update, params: { id: user.id, user: { phone_number: "+14155550123" } })

        activity = activities("user.phone_changed").sole
        expect(activity.owner).to eq(admin)
        expect(activity.parameters).to eq("change" => "added", "last_four" => "0123")
      end

      it "logs only a confirmation, owned by the admin, for an email change" do
        patch(:update, params: { id: user.id, user: { email: "new@example.org" } })

        expect(user.reload.email).to eq("new@example.org")
        expect(activities("user_email_update.requested")).to be_empty
        activity = activities("user_email_update.confirmed").sole
        expect(activity.owner).to eq(admin)
        expect(activity.recipient).to eq(user)
        expect(activity.parameters).to be_empty
      end
    end
  end

  describe "#edit_payout" do
    render_views

    before do
      create(:event, id: EventMappingEngine::EventIds::REIMBURSEMENT_CLEARING)
      stub_request(:get, /api\.column\.com\/institutions/) # the wire factory's recipient bank is German
        .to_return(status: 200, body: { country_code: "DE" }.to_json, headers: { "Content-Type" => "application/json" })
    end

    def report_with_failed_wire_payout(user)
      payout_method = user.personal_legal_entity.payout_methods.create!(default: true, details: build(:ach_transfer_payout_method_details))
      report = create(:reimbursement_report, user:, legal_entity_payout_method: payout_method, aasm_state: :reimbursed, name: "Train tickets") # paid out by wire below
      Reimbursement::PayoutHolding.create!(report:, amount_cents: 10_00, aasm_state: :settled, wire: create(:wire, event: create(:event, :with_positive_balance))).tap do |payout_holding|
        payout_holding.mark_sent!
        payout_holding.mark_failed!
      end
      payout_method
    end

    it "greys out Wise when the new method would be applied to a payout that failed on another rail" do
      user = create(:user)
      report_with_failed_wire_payout(user).archive!
      create_session(user, verified: true)

      get(:edit_payout)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("The failed international wire payout for &quot;Train tickets&quot; can&#39;t be sent again as a Wise transfer.")
      expect(Nokogiri::HTML(response.body).at_css("input[value='LegalEntity::PayoutMethod::WiseTransfer']")["disabled"]).to eq("disabled")
    end

    it "keeps Wise available when the new method would not become the default" do
      user = create(:user)
      report_with_failed_wire_payout(user)
      create_session(user, verified: true)

      get(:edit_payout)

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("can&#39;t be sent again as a Wise transfer")
      expect(Nokogiri::HTML(response.body).at_css("input[value='LegalEntity::PayoutMethod::WiseTransfer']")["disabled"]).to be_nil
    end
  end

  describe "#admin_details_payments" do
    render_views

    it "lists the payments sent to the user's legal entities, newest first, for an auditor" do
      auditor = create(:user, :make_auditor)
      user = create(:user)
      payee = create(:payee, legal_entity: user.personal_legal_entity)
      # Insertion order deliberately differs from `created_at desc`.
      older = create(:payment, payee:, purpose: "Older payment", created_at: 2.days.ago)
      newer = create(:payment, payee:, purpose: "Newer payment", created_at: 1.hour.ago)
      create(:payment, purpose: "Someone else's payment")
      create_session(auditor, verified: true)

      get(:admin_details_payments, params: { id: user.id })

      expect(response).to have_http_status(:ok)
      # The page HTML-escapes these, and the event factory's Faker name can carry an apostrophe ("O'Kon")
      expect(response.body).to include("Newer payment", "Older payment", ERB::Util.html_escape(payee.event.name))
      expect(response.body).not_to include(ERB::Util.html_escape("Someone else's payment"))
      expect(response.body.index(payment_path(newer))).to be < response.body.index(payment_path(older))
    end

    it "shows a blank slate when the user has received no payments" do
      auditor = create(:user, :make_auditor)
      user = create(:user)
      create_session(auditor, verified: true)

      get(:admin_details_payments, params: { id: user.id })

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("No payments received")
    end

    it "is not available to regular users" do
      user = create(:user)
      other = create(:user)
      create_session(user, verified: true)

      get(:admin_details_payments, params: { id: other.id })

      expect(response).not_to have_http_status(:ok)
    end
  end

  describe "#admin_details_missing_receipts" do
    render_views
    include_context "card locking charges"

    it "lists the user's card charges missing a receipt as ledger rows" do
      create_session(create(:user, :make_admin), verified: true)
      charge = create_settled_card_charge(user:, settled_at: 1.day.ago)
      create_settled_card_charge(user:, settled_at: 2.days.ago, uploaded_at: 1.day.ago)

      get :admin_details_missing_receipts, params: { id: user.id }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Missing receipts")
      expect(response.parsed_body.css("tr.transaction").size).to eq(1)
      expect(response.parsed_body.at_css(".#{ActionView::RecordIdentifier.dom_id(charge, :badges)}")).to be_present
    end
  end

  describe "#revoke_oauth_application" do
    let(:user) { create(:user) }
    let!(:application) { Doorkeeper::Application.create!(name: "Acme Bot", redirect_uri: "https://example.com/callback", owner: create(:user), scopes: "read") }

    around do |example|
      PublicActivity.with_tracking { example.run }
    end

    it "logs one activity for the app, however many tokens it had" do
      create(:api_token, user:, application:, created_at: 1.day.ago)
      latest = create(:api_token, user:, application:)
      create_session(user, verified: true)

      expect {
        delete(:revoke_oauth_application, params: { id: application.id })
      }.to change(PublicActivity::Activity.where(key: "api_token.revoked"), :count).by(1)

      expect(user.api_tokens.not_revoked).to be_empty
      expect(PublicActivity::Activity.where(key: "api_token.revoked").sole).to have_attributes(
        owner: user,
        recipient: user,
        trackable_id: latest.id,
        event_id: nil,
        parameters: { "application_name" => "Acme Bot" },
      )
    end

    it "logs nothing when the app has no live tokens" do
      create(:api_token, user:, application:, revoked_at: 1.day.ago)
      create_session(user, verified: true)

      expect {
        delete(:revoke_oauth_application, params: { id: application.id })
      }.not_to change(PublicActivity::Activity.where(trackable_type: "ApiToken"), :count)
    end

    it "still revokes the app when the activity can't be logged" do
      create(:api_token, user:, application:)
      create_session(user, verified: true)
      allow_any_instance_of(ApiToken).to receive(:create_revoked_activity).and_raise(ActiveRecord::RecordNotFound)

      expect {
        delete(:revoke_oauth_application, params: { id: application.id })
      }.not_to raise_error

      expect(user.api_tokens.not_revoked).to be_empty
    end
  end

  describe "#make_oauth_authorization_eternal" do
    let(:user) { create(:user) }
    let(:application) { Doorkeeper::Application.create!(name: "HCB Mobile", redirect_uri: "https://example.com/callback", owner: create(:user), scopes: "read") }
    let!(:token) { create(:api_token, user:, application:) }

    around do |example|
      PublicActivity.with_tracking { example.run }
    end

    it "logs the admin making a token permanent" do
      admin = create(:user, :make_admin)
      create_session(admin, verified: true)

      expect {
        post(:make_oauth_authorization_eternal, params: { id: token.id })
      }.to change(PublicActivity::Activity.where(key: "api_token.made_eternal"), :count).by(1)

      expect(token.reload.expires_in).to be_nil
      expect(PublicActivity::Activity.where(key: "api_token.made_eternal").sole).to have_attributes(
        owner: admin,
        recipient: user,
        trackable: token,
        event_id: nil,
        parameters: { "application_name" => "HCB Mobile" },
      )
    end

    it "logs nothing when a non-admin tries" do
      create_session(user, verified: true)

      expect {
        post(:make_oauth_authorization_eternal, params: { id: token.id })
      }.not_to change(PublicActivity::Activity.where(trackable_type: "ApiToken"), :count)

      expect(token.reload.expires_in).not_to be_nil
    end
  end
end
