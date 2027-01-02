# frozen_string_literal: true

require "rails_helper"

RSpec.describe ProcessLoginService do
  include WebAuthnSupport

  def setup_context
    user = create(:user)
    login = create(:login, user:)
    service = described_class.new(login:)

    { user:, login:, service: }
  end

  describe "#process_webauthn" do
    it "errors on invalid json" do
      setup_context => { service: }

      ok = service.process_webauthn(
        raw_credential: "INVALID",
        challenge: "INVALID"
      )

      expect(ok).to be(false)
      expect(service.errors.messages).to eq({ base: ["Invalid passkey or security key"] })
    end

    it "errors if we can't find a matching credential in the db" do
      setup_context => { service:, login:, user: }
      webauthn_credential = create_webauthn_credential(user:)

      # Remove the record from the DB (but it still exists in the client)
      webauthn_credential.destroy!

      webauthn_challenge = generate_webauthn_challenge(user:)
      credential = get_webauthn_credential(challenge: webauthn_challenge)

      ok = service.process_webauthn(
        raw_credential: JSON.dump(credential),
        challenge: webauthn_challenge
      )

      expect(ok).to be(false)
      expect(service.errors.messages).to eq({ base: ["Invalid passkey or security key"] })
      expect(login.reload.authenticated_with_webauthn).to be_nil
    end

    it "errors if we can't validate the provided credential" do
      setup_context => { service:, user: }
      create_webauthn_credential(user:)

      webauthn_challenge = generate_webauthn_challenge(user:)
      credential = get_webauthn_credential(challenge: webauthn_challenge)

      # Use the credential a first time
      expect(
        service.process_webauthn(
          raw_credential: JSON.dump(credential),
          challenge: webauthn_challenge
        )
      ).to eq(true)

      # Set up a second login
      login = create(:login, user:)
      service = described_class.new(login:)

      # Attempt to use the same credential again
      ok = service.process_webauthn(
        raw_credential: JSON.dump(credential),
        challenge: webauthn_challenge
      )

      expect(ok).to be(false)
      expect(service.errors.messages).to eq({ base: ["Failed to verify passkey or security key"] })
      expect(login.reload.authenticated_with_webauthn).to be_nil
    end

    it "succeeds when the provided credential is valid" do
      setup_context => { service:, login:, user: }
      webauthn_credential = create_webauthn_credential(user:)
      initial_sign_count = webauthn_credential.sign_count

      webauthn_challenge = generate_webauthn_challenge(user:)
      credential = get_webauthn_credential(challenge: webauthn_challenge)

      ok = service.process_webauthn(
        raw_credential: JSON.dump(credential),
        challenge: webauthn_challenge
      )

      expect(ok).to be(true)
      expect(service.errors.messages).to be_empty
      expect(login.reload.authenticated_with_webauthn).to eq(true)
      expect(webauthn_credential.reload.sign_count).to eq(initial_sign_count + 1)
    end

    describe "with 2fa on" do
      let(:user) { create(:user) }

      def add_key(trusted: false, both_factors: true)
        create_webauthn_credential(user:, trusted:).tap do
          user.update!(use_two_factor_authentication: true, use_passkey_as_both_factors: both_factors)
        end
      end

      def use_key(login, user_verified:)
        challenge = generate_webauthn_challenge(user:)
        credential = get_passkey_credential(user:, challenge:, user_verified:)
        expect(described_class.new(login:).process_webauthn(raw_credential: JSON.dump(credential), challenge:)).to be(true)
        login.reload
      end

      it "completes the login with a trusted key that verified the user" do
        add_key(trusted: true)

        login = use_key(create(:login, user:), user_verified: true)

        expect(login).to be_complete
        expect(login.authentication_factors).to eq({ "webauthn" => true })
        expect(user.preferred_login_methods).to eq([:webauthn])
      end

      it "needs another factor by default, but still records that the key is trusted" do
        key = create_webauthn_credential(user:)
        user.update!(use_two_factor_authentication: true)
        login = use_key(create(:login, user:), user_verified: true)
        expect(login).not_to be_complete

        login.update!(authenticated_with_email: true)
        expect(key.reload).to be_trusted_as_both_factors
        expect(use_key(create(:login, user:), user_verified: true)).not_to be_complete

        user.update!(use_passkey_as_both_factors: true)
        expect(use_key(create(:login, user:), user_verified: true)).to be_complete
      end

      it "completes an admin's login with a trusted key too" do
        add_key(trusted: true)
        user.update!(access_level: :admin)

        expect(use_key(create(:login, user:), user_verified: true)).to be_complete
      end

      it "needs another factor again once the setting is turned off" do
        add_key(trusted: true)
        user.update!(use_passkey_as_both_factors: false)

        expect(use_key(create(:login, user:), user_verified: true)).not_to be_complete
      end

      it "needs another factor when a trusted key didn't verify the user" do
        add_key(trusted: true)

        expect(use_key(create(:login, user:), user_verified: false)).not_to be_complete
      end

      it "needs another factor for an untrusted key, however often it's used" do
        key = add_key
        login = create(:login, user:)

        2.times { expect(use_key(login, user_verified: true)).not_to be_complete }
        expect(use_key(create(:login, user:), user_verified: true)).not_to be_complete
        expect(key.reload).not_to be_trusted_as_both_factors
      end

      it "trusts a key once it's used before an emailed code" do
        key = add_key
        login = use_key(create(:login, user:), user_verified: true)
        login.update!(authenticated_with_email: true)

        expect(login.reload).to be_complete
        expect(key.reload).to be_trusted_as_both_factors
        expect(use_key(create(:login, user:), user_verified: true)).to be_complete
      end

      it "trusts a key once it's used after an emailed code" do
        key = add_key
        login = create(:login, user:)
        login.update!(authenticated_with_email: true)

        expect(use_key(login, user_verified: true)).to be_complete
        expect(key.reload).to be_trusted_as_both_factors
      end

      # Anyone signed in can set these up, so they don't show the key is the owner's
      %i[sms totp backup_code].each do |method|
        it "doesn't trust a key used with #{method} instead of an emailed code" do
          key = add_key
          login = use_key(create(:login, user:), user_verified: true)
          login.update!("authenticated_with_#{method}": true)

          expect(login.reload).to be_complete
          expect(key.reload).not_to be_trusted_as_both_factors
        end
      end

      it "completes the login when a trusted key follows another factor" do
        add_key(trusted: true)
        login = create(:login, user:)
        login.update!(authenticated_with_email: true)

        expect(use_key(login, user_verified: true)).to be_complete
      end

      it "doesn't trust a key that didn't verify the user" do
        key = add_key
        login = use_key(create(:login, user:), user_verified: false)
        login.update!(authenticated_with_email: true)

        expect(login.reload).to be_complete
        expect(key.reload).not_to be_trusted_as_both_factors
      end

      it "doesn't trust a key for a reauthentication" do
        key = add_key
        login = use_key(create(:login, user:, is_reauthentication: true), user_verified: true)

        expect(login).to be_complete
        expect(key.reload).not_to be_trusted_as_both_factors
      end

      it "still reauthenticates with a trusted key" do
        add_key(trusted: true)

        expect(use_key(create(:login, user:, is_reauthentication: true), user_verified: true)).to be_complete
      end
    end

    it "doesn't trust a key used by itself with 2fa off" do
      user = create(:user)
      key = create_webauthn_credential(user:)
      login = create(:login, user:)
      challenge = generate_webauthn_challenge(user:)
      credential = get_passkey_credential(user:, challenge:, user_verified: true)

      described_class.new(login:).process_webauthn(raw_credential: JSON.dump(credential), challenge:)

      expect(login.reload).to be_complete
      expect(key.reload).not_to be_trusted_as_both_factors
    end

    it "errors instead of raising on a credential that isn't one" do
      setup_context => { service:, login:, user: }
      create_webauthn_credential(user:)
      webauthn_challenge = generate_webauthn_challenge(user:)
      credential = get_webauthn_credential(challenge: webauthn_challenge)

      malformed = [
        nil,
        "[]",
        "{}",
        JSON.dump(credential.merge("id" => { "$ne" => "" })),
        JSON.dump(credential.merge("response" => "")),
        JSON.dump(credential.merge("response" => credential["response"].merge("authenticatorData" => []))),
      ]

      malformed.each do |raw_credential|
        expect(service.process_webauthn(raw_credential:, challenge: webauthn_challenge)).to be(false), raw_credential.inspect
      end
      expect(login.reload.authenticated_with_webauthn).to be_nil
    end

    # The gem raises RuntimeError for a wrong type, and for a misconfigured origin
    it "reports a verification error that isn't an ordinary failed check" do
      setup_context => { service:, login:, user: }
      create_webauthn_credential(user:)
      webauthn_challenge = generate_webauthn_challenge(user:)
      credential = get_webauthn_credential(challenge: webauthn_challenge)

      expect(Rails.error).to receive(:report).with(an_instance_of(RuntimeError)).once

      expect(service.process_webauthn(raw_credential: JSON.dump(credential.merge("type" => "nope")), challenge: webauthn_challenge)).to be(false)
      expect(service.process_webauthn(raw_credential: JSON.dump(credential), challenge: generate_webauthn_challenge(user:))).to be(false)
      expect(login.reload.authenticated_with_webauthn).to be_nil
    end

    it "errors instead of raising when the session has no challenge" do
      setup_context => { service:, login:, user: }
      create_webauthn_credential(user:)
      credential = get_webauthn_credential(challenge: generate_webauthn_challenge(user:))

      ok = service.process_webauthn(raw_credential: JSON.dump(credential), challenge: nil)

      expect(ok).to be(false)
      expect(service.errors.messages).to eq({ base: ["Failed to verify passkey or security key"] })
      expect(login.reload.authenticated_with_webauthn).to be_nil
    end

    it "errors if the credential's user handle belongs to someone else" do
      setup_context => { service:, login:, user: }
      create_webauthn_credential(user:)
      other_user = create(:user, webauthn_id: WebAuthn.generate_user_id)

      webauthn_challenge = generate_webauthn_challenge(user:)
      credential = get_passkey_credential(user: other_user, challenge: webauthn_challenge, user_verified: true)

      ok = service.process_webauthn(
        raw_credential: JSON.dump(credential),
        challenge: webauthn_challenge
      )

      expect(ok).to be(false)
      expect(service.errors.messages).to eq({ base: ["Invalid passkey or security key"] })
      expect(login.reload.authenticated_with_webauthn).to be_nil
    end
  end

  describe "#process_totp" do
    it "errors if the user doesn't have totp configured" do
      setup_context => { service:, login: }

      ok = service.process_totp(code: "123-456")

      expect(ok).to be(false)
      expect(service.errors.messages).to eq({ base: ["Invalid one-time password"] })
      expect(login.reload.authenticated_with_totp).to be_nil
    end

    it "errors if the code is invalid" do
      freeze_time do
        setup_context => { service:, user:, login: }
        totp = user.create_totp!
        code = ROTP::TOTP.new(totp.secret, issuer: User::Totp::ISSUER).at(Time.now)

        travel(1.hour) # the code should now be expired

        ok = service.process_totp(code:)

        expect(ok).to be(false)
        expect(service.errors.messages).to eq({ base: ["Invalid one-time password"] })
        expect(login.reload.authenticated_with_totp).to be_nil
      end
    end

    it "succeeds when the code is valid" do
      freeze_time do
        setup_context => { service:, user:, login: }
        totp = user.create_totp!
        code = ROTP::TOTP.new(totp.secret, issuer: User::Totp::ISSUER).at(Time.now)

        ok = service.process_totp(code:)

        expect(ok).to be(true)
        expect(totp.reload.last_used_at).to eq(Time.zone.now)
        expect(login.reload.authenticated_with_totp).to eq(true)
        expect(service.errors).to be_empty
      end
    end
  end

  describe "#process_login_code" do
    context "sms" do
      def stub_twilio(user:, success: true)
        verification_service = instance_double(TwilioVerificationService)
        expect(verification_service).to(
          receive(:check_verification_token)
            .with(user.phone_number, "123456")
            .and_return(success)
        )
        expect(TwilioVerificationService).to receive(:new).and_return(verification_service)
      end

      it "errors on invalid codes" do
        setup_context => { service:, user:, login: }
        stub_twilio(user:, success: false)

        ok = service.process_login_code(code: "123-456", sms: true)

        expect(ok).to be(false)
        expect(service.errors.messages).to eq({ base: ["Invalid login code"] })
        expect(login.reload.authenticated_with_sms).to be_nil
      end

      it "succeeds when the provided code is valid" do
        setup_context => { service:, user:, login: }
        stub_twilio(user:, success: true)

        ok = service.process_login_code(code: "123-456", sms: true)

        expect(ok).to be(true)
        expect(service.errors).to be_empty
        expect(login.reload.authenticated_with_sms).to eq(true)
      end
    end

    context "email" do
      it "errors on invalid codes" do
        setup_context => { service:, user:, login: }

        ok = service.process_login_code(code: "123-456", sms: false)

        expect(ok).to be(false)
        expect(login.reload.authenticated_with_email).to be_nil
        expect(service.errors.messages).to eq({ base: ["Invalid login code"] })
      end

      it "succeeds when the provided code is valid" do
        setup_context => { service:, user:, login: }
        login_code = create(:login_code, user:)

        ok = service.process_login_code(code: login_code.code, sms: false)

        expect(ok).to be(true)
        expect(login.reload.authenticated_with_email).to eq(true)
        expect(service.errors).to be_empty
      end

      context "attempt limits" do
        def guess_wrong(login:, times:)
          times.times do
            expect(described_class.new(login:).process_login_code(code: "000-000", sms: false)).to be(false)
          end
        end

        it "rejects even the right code once a login has had too many guesses" do
          setup_context => { service:, user:, login: }
          login_code = create(:login_code, user:)
          guess_wrong(login:, times: ProcessLoginService::MAX_EMAIL_CODE_ATTEMPTS_PER_LOGIN)

          ok = service.process_login_code(code: login_code.code, sms: false)

          expect(ok).to be(false)
          expect(service.errors.messages).to eq({ base: ["Too many incorrect login codes. Please start again and request a new code."] })
          expect(login.reload.authenticated_with_email).to be_nil
          expect(login_code.reload.used_at).to be_nil
        end

        it "caps guesses per user across logins" do
          user = create(:user)
          per_login = ProcessLoginService::MAX_EMAIL_CODE_ATTEMPTS_PER_LOGIN
          per_user = ProcessLoginService::MAX_EMAIL_CODE_ATTEMPTS_PER_USER
          (per_user / per_login).times { guess_wrong(login: create(:login, user:), times: per_login) }

          login_code = create(:login_code, user:)
          service = described_class.new(login: create(:login, user:))
          ok = service.process_login_code(code: login_code.code, sms: false)

          expect(ok).to be(false)
          expect(service.errors.messages).to eq({ base: ["Too many incorrect login codes. Please try again later."] })
        end

        it "allows guesses again once the window has passed" do
          user = create(:user)
          guess_wrong(login: create(:login, user:), times: ProcessLoginService::MAX_EMAIL_CODE_ATTEMPTS_PER_LOGIN)
          guess_wrong(login: create(:login, user:), times: ProcessLoginService::MAX_EMAIL_CODE_ATTEMPTS_PER_LOGIN)

          travel(ProcessLoginService::EMAIL_CODE_ATTEMPTS_WINDOW + 1.minute)

          login_code = create(:login_code, user:)
          expect(described_class.new(login: create(:login, user:)).process_login_code(code: login_code.code, sms: false)).to be(true)
        end

        it "records each attempt with where it came from" do
          user = create(:user)
          login = create(:login, user:)
          login_code = create(:login_code, user:)
          service = described_class.new(login:, ip_address: "198.51.100.7", user_agent: "fake firefox")

          service.process_login_code(code: "000-000", sms: false)
          service.process_login_code(code: login_code.code, sms: false)

          expect(login.attempts.order(:id).pluck(:status, :factor)).to eq([["failed", "email"], ["succeeded", "email"]])
          expect(login.attempts.pluck(:ip_address).map(&:to_s).uniq).to eq(["198.51.100.7"])
          expect(login.attempts.pluck(:user_agent).uniq).to eq(["fake firefox"])
        end

        it "doesn't let attempts past the cap extend the lockout" do
          user = create(:user)
          per_login = ProcessLoginService::MAX_EMAIL_CODE_ATTEMPTS_PER_LOGIN
          (ProcessLoginService::MAX_EMAIL_CODE_ATTEMPTS_PER_USER / per_login).times { guess_wrong(login: create(:login, user:), times: per_login) }

          travel(30.minutes)
          guess_wrong(login: create(:login, user:), times: 20)
          expect(Login::Attempt.joins(:login).where(logins: { user_id: user.id }).blocked.count).to eq(20)

          travel(ProcessLoginService::EMAIL_CODE_ATTEMPTS_WINDOW - 29.minutes)
          login_code = create(:login_code, user:)
          expect(described_class.new(login: create(:login, user:)).process_login_code(code: login_code.code, sms: false)).to be(true)
        end

        it "doesn't count a successful sign-in against the user" do
          user = create(:user)
          ProcessLoginService::MAX_EMAIL_CODE_ATTEMPTS_PER_USER.times do
            login_code = create(:login_code, user:)
            expect(described_class.new(login: create(:login, user:)).process_login_code(code: login_code.code, sms: false)).to be(true)
          end

          login_code = create(:login_code, user:)
          expect(described_class.new(login: create(:login, user:)).process_login_code(code: login_code.code, sms: false)).to be(true)
        end
      end
    end
  end

  describe "#process_backup_code" do
    it "errors if the code is invalid" do
      setup_context => { service:, login: }

      ok = service.process_backup_code(code: "abc123")

      expect(ok).to be(false)
      expect(login.reload.authenticated_with_backup_code).to be_nil
      expect(service.errors.messages).to eq({ base: ["Invalid backup code, please try again."] })
    end

    it "errors if the code has already been used" do
      setup_context => { service:, user:, login: }

      backup_code = user.generate_backup_codes!.first
      user.activate_backup_codes!
      expect(user.redeem_backup_code!(backup_code)).to be(true)

      ok = service.process_backup_code(code: backup_code)
      expect(ok).to be(false)
      expect(login.reload.authenticated_with_backup_code).to be_nil
      expect(service.errors.messages).to eq({ base: ["Invalid backup code, please try again."] })
    end

    it "succeeds when the provided code is valid" do
      setup_context => { service:, user:, login: }

      backup_code = user.generate_backup_codes!.first
      user.activate_backup_codes!

      ok = service.process_backup_code(code: backup_code)

      expect(ok).to be(true)
      expect(login.reload.authenticated_with_backup_code).to eq(true)
      expect(service.errors).to be_empty

      expect(user.backup_codes.active.count).to eq(9)
      used = user.backup_codes.used.sole
      expect(used.authenticate_code(backup_code)).to be_truthy
    end
  end
end
