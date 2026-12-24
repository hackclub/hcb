# frozen_string_literal: true

require "rails_helper"

RSpec.describe UserService::EnrollSmsAuth do
  # Old enough to pass the fresh-account guard on `start_verification`. The
  # number is set after creation because `User#format_number` (`before_create`)
  # strips the `+` that `start_verification` requires.
  let(:user) do
    create(:user, created_at: 2.days.ago).tap { |u| u.update!(phone_number: "+18005550100") }
  end
  let(:verification_service) { instance_double(TwilioVerificationService) }

  before do
    allow(TwilioVerificationService).to receive(:new).and_return(verification_service)
  end

  describe "#start_verification" do
    it "sends a verification code to the user's number" do
      allow(verification_service).to receive(:send_verification_request)

      described_class.new(user).start_verification

      expect(verification_service).to have_received(:send_verification_request).with(user.phone_number)
    end

    it "tells the user why Twilio couldn't send the code and what to do next" do
      allow(verification_service).to(
        receive(:send_verification_request)
          .and_raise(TwilioVerificationService::DeliveryFailed.new("60205", "that number is a landline and can't receive text messages"))
      )

      expect { described_class.new(user).start_verification }.to raise_error(
        UserService::EnrollSmsAuth::SMSEnrollmentError,
        "We couldn't send a verification code to your phone number: that number is a landline and can't receive text messages (Twilio error 60205). " \
        "Please try a different phone number, or contact hcb@hackclub.com for further assistance."
      )
    end

    it "handles unsupported countries the same way" do
      allow(verification_service).to(
        receive(:send_verification_request)
          .and_raise(TwilioVerificationService::CountryNotSupported.new("21408"))
      )

      expect { described_class.new(user).start_verification }.to raise_error(
        UserService::EnrollSmsAuth::SMSEnrollmentError,
        /SMS isn't available in that number's country \(Twilio error 21408\)\. Please try a different phone number, or contact hcb@hackclub\.com/
      )
    end
  end

  describe "#complete_verification" do
    around do |example|
      PublicActivity.with_tracking { example.run }
    end

    # Setting the number in `let(:user)` logs it as added; only what
    # verification itself logs matters here.
    let(:phone_activities) { PublicActivity::Activity.where(key: "user.phone_changed") }

    before { user }

    it "logs the number being added when it's first set" do
      expect(phone_activities.sole.parameters).to eq("change" => "added", "last_four" => "0100")
    end

    it "verifies the number without logging a phone number change" do
      allow(verification_service).to receive(:check_verification_token).with(user.phone_number, "123456").and_return(true)

      expect { described_class.new(user).complete_verification("123456") }.not_to(change { phone_activities.count })

      expect(user.reload.phone_number_verified).to be(true)
      expect(user.phone_number).to eq("+18005550100")
    end

    it "logs nothing when re-verifying a number that was verified before" do
      user.update!(phone_number_verified: true)
      user.update!(phone_number_verified: false)
      allow(verification_service).to receive(:check_verification_token).and_return(true)

      expect { described_class.new(user).complete_verification("123456") }.not_to(change { phone_activities.count })

      expect(user.reload.phone_number_verified).to be(true)
    end

    it "logs nothing when the code is wrong" do
      allow(verification_service).to receive(:check_verification_token).and_return(false)

      expect {
        expect { described_class.new(user).complete_verification("000000") }.to raise_error(Errors::InvalidLoginCode)
      }.not_to(change { phone_activities.count })

      expect(user.reload.phone_number_verified).to be(false)
    end
  end
end
