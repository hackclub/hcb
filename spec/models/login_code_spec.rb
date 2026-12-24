# frozen_string_literal: true

require "rails_helper"

describe LoginCode do
  around(:example) do |example|
    Timeout.timeout(5, Timeout::Error, "Possible infinite loop", &example)
  end

  context "when LoginCode is created" do
    it "is valid and generates a code" do
      login_code = create(:login_code)
      expect(login_code.code.length).to eq(6)
      expect(login_code).to be_valid
    end
  end

  describe "#pretty" do
    it "formats with a - in the middle" do
      login_code = create(:login_code)
      expect(login_code.pretty.length).to eq(7)
      expect(login_code.pretty[3]).to eq("-")
    end
  end

  describe "#active?" do
    it "is true when used_at is nil" do
      login_code = create(:login_code, used_at: nil)
      expect(login_code).to be_active
    end

    it "is false when used_at is present" do
      login_code = create(:login_code, used_at: DateTime.current)
      expect(login_code).to_not be_active
    end

    it "is false when expired" do
      login_code = create(:login_code)
      expect(login_code).to be_active

      travel LoginCode::EXPIRATION + 1.second

      expect(login_code).to_not be_active
    end
  end

  describe "#generate_code" do
    it "doesn't randomize when a specific code is provided" do
      login_code = create(:login_code, code: "123456")
      expect(login_code.code).to eq("123456")
    end

    it "zero-pads short random numbers" do
      allow(SecureRandom).to receive(:random_number).and_call_original
      allow(SecureRandom).to receive(:random_number).with(1_000_000).and_return(42)

      expect(create(:login_code).code).to eq("000042")
    end

    it "stores only a digest of the code" do
      login_code = create(:login_code, code: "123456")
      reloaded = LoginCode.find(login_code.id)

      expect(reloaded.code).to be_nil
      expect(reloaded.code_digest).not_to include("123456")
      expect(reloaded.matches_code?("123456")).to be(true)
      expect(reloaded.matches_code?("654321")).to be(false)
    end

    it "binds the digest to the user" do
      login_code = create(:login_code, code: "123456")
      other = create(:login_code, code: "123456")

      expect(login_code.code_digest).not_to eq(other.code_digest)
    end

    it "doesn't regenerate the code when loading an existing record" do
      login_code = create(:login_code)

      expect { LoginCode.find(login_code.id) }.not_to(change { login_code.reload.code_digest })
      expect(LoginCode.find(login_code.id)).not_to be_changed
    end
  end
end
