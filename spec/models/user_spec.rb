# frozen_string_literal: true

require "rails_helper"

RSpec.describe User, type: :model do
  it "is valid" do
    user = create(:user)

    expect(user).to be_valid
  end

  it "is admin" do
    user = create(:user, access_level: :admin)

    expect(user).to be_admin
  end

  describe "nondisposable email validation" do
    it "suggests the real domain for a known typo domain" do
      user = build(:user, email: "someone@gmail.con")

      expect(user).to_not be_valid
      expect(user.errors[:email]).to eq(["looks like a typo. Did you mean someone@gmail.com?"])
    end

    it "uses the generic message for a non-typo disposable domain" do
      user = build(:user, email: "someone@tormails.com")

      expect(user).to_not be_valid
      expect(user.errors[:email]).to eq(["provider is unsupported. Please try with another email address."])
    end

    it "suggests gmail.com for googlemail.com, which aliases the same mailbox" do
      user = build(:user, email: "someone@googlemail.com")

      expect(user).to_not be_valid
      expect(user.errors[:email]).to eq(["looks like a typo. Did you mean someone@gmail.com?"])
    end

    it "only blocks disposable domains on create, leaving existing accounts usable" do
      user = create(:user, email: "someone@gmail.com")
      user.update_column(:email, "someone@googlemail.com")

      expect(user.reload).to be_valid
    end

    it "allows major providers and school domains" do
      %w[gmail.com hackclub.com outlook.com icloud.com student.hbuhsd.edu].each do |domain|
        user = build(:user, email: "someone@#{domain}")

        expect(user).to be_valid, "expected #{domain} to be allowed"
      end
    end

    it "allows a provider's regional domains" do
      %w[outlook.de outlook.fr yahoo.fr yahoo.ca hotmail.co.uk].each do |domain|
        user = build(:user, email: "someone@#{domain}")

        expect(user).to be_valid, "expected #{domain} to be allowed"
      end
    end

    it "suggests icloud.com for icloud.co" do
      user = build(:user, email: "someone@icloud.co")

      expect(user).to_not be_valid
      expect(user.errors[:email]).to eq(["looks like a typo. Did you mean someone@icloud.com?"])
    end
  end

  context "birthday validations" do
    it "fails validation when birthday is removed" do
      user = create(:user, full_name: "Caleb Denio")
      expect(user).to be_valid

      user.update(birthday: 13.years.ago)
      expect(user).to be_valid

      user.update(birthday: nil)
      expect(user).to_not be_valid
    end

    it "can change it from nil when it's valid" do
      user = create(:user)
      dob = 13.years.ago

      user.update(birthday: dob)
      expect(user).to be_valid
    end

    it "can still update other attributes if it's nil" do
      user = create(:user, full_name: "Turing, Alan")

      user.update(full_name: "Turing Alan")
      expect(user).to be_valid
    end
  end

  context "when full_name is removed" do
    it "fails validation" do
      user = create(:user, full_name: "Caleb Denio")
      expect(user.full_name).to eq("Caleb Denio")

      user.update(full_name: "")
      expect(user).to_not be_valid
    end
  end

  describe "#initials" do
    context "when missing name" do
      it "returns initials from email" do
        user = create(:user, email: "user1@example.com", full_name: nil)

        expect(user.initials).to eql("U")
      end
    end
  end

  describe "#safe_name" do
    context "when initial name is really long" do
      it "returns safe_name max of 24 chars" do
        user = create(:user, full_name: "Thisisareallyreallylongfirstnamethatembursewillnotlike Last")

        expect(user.safe_name).to eql("Thisisareallyreallylo L")
        expect(user.safe_name.length).to eql(23)
      end
    end
  end

  describe "#first_name" do
    context "when name is downcased" do
      it "returns" do
        user = create(:user, full_name: "ann marie")

        expect(user.first_name).to eql("ann")
      end
    end

    context "when multiple first names" do
      it "returns actual first name" do
        user = create(:user, full_name: "Prof. Donald Ervin Knuth")

        expect(user.first_name).to eql("Donald")
      end
    end

    context "when name entered with comma" do
      it "returns actual first name" do
        user = create(:user, full_name: "Turing, Alan M.")

        expect(user.first_name).to eql("Alan")
      end
    end
  end

  describe "#last_name" do
    it "returns actual last name" do
      user = create(:user, full_name: "Ken Griffey Jr.")

      expect(user.last_name).to eql("Griffey")
    end

    context "when name is downcased" do
      it "returns" do
        user = create(:user, full_name: "ann marie")

        expect(user.last_name).to eql("marie")
      end
    end

    context "when entered with comma" do
      it "returns actual last name" do
        user = create(:user, full_name: "Carreño Quiñones, María-Jose")

        expect(user.last_name).to eql("Quiñones")
      end
    end
  end

  describe "#initial_name" do
    it "returns" do
      user = create(:user, full_name: "First Last")

      expect(user.initial_name).to eql("First L")
    end

    context "when first name is missing" do
      it "is invalid" do
        user = build(:user, full_name: "Last")

        expect(user).not_to be_valid
        expect(user.errors[:full_name]).not_to be_empty
      end
    end

    context "when last name is missing" do
      it "is invalid" do
        user = build(:user, full_name: "First")

        expect(user).not_to be_valid
        expect(user.errors[:full_name]).not_to be_empty
      end
    end

    context "when full_name is nil" do
      it "returns" do
        user = create(:user, email: "user1@example.com", full_name: nil)

        expect(user.initial_name).to eql("user1")
      end
    end
  end

  describe "teenager status" do
    let(:first_student_attrs) do
      { name: "first", league: "frc", team_number: "1234", role: "student_leader" }
    end
    let(:first_coach_attrs) do
      { name: "first", league: "frc", team_number: "1234", role: "head_coach" }
    end

    it "marks a user with no birthday but a FIRST student affiliation as a teenager" do
      user = create(:user, affiliations_attributes: [first_student_attrs])

      expect(user).to be_is_teenager
      expect(user.teenager).to be true
      expect(user.joined_as_teenager).to be true
    end

    it "does not mark a FIRST head coach as a teenager" do
      user = create(:user, affiliations_attributes: [first_coach_attrs])

      expect(user).not_to be_is_teenager
      expect(user.teenager).not_to be true
    end

    it "syncs the teenager column when a FIRST student affiliation is added later" do
      user = create(:user)
      expect(user.teenager).not_to be true

      user.update!(affiliations_attributes: [first_student_attrs])

      expect(user.reload.teenager).to be true
      expect(user.joined_as_teenager).to be true
    end

    it "still respects the birthday-based check when there is no FIRST affiliation" do
      user = create(:user, birthday: 16.years.ago)

      expect(user).to be_is_teenager
      expect(user.teenager).to be true
    end

    it "lets birthday take precedence over a FIRST student affiliation when both are present" do
      user = create(:user, birthday: 30.years.ago, affiliations_attributes: [first_student_attrs])

      expect(user).not_to be_is_teenager
      expect(user.teenager).to be false
      expect(user.joined_as_teenager).to be false
    end
  end

  describe "#locked?" do
    context "when locked" do
      it "returns" do
        user = create(:user, locked_at: Time.now)
        expect(user).to be_locked
      end
    end

    context "when unlocked" do
      it "returns" do
        user = create(:user, locked_at: nil)
        expect(user).not_to be_locked
      end
    end
  end

  describe "#lock!" do
    let(:application) { Doorkeeper::Application.create!(name: "Test App", redirect_uri: "https://example.com/callback", owner: create(:user)) }

    it "locks" do
      user = create(:user, locked_at: nil)
      user.lock!
      expect(user).to be_locked
    end

    it "revokes every API token, including expired ones that still hold a refresh token" do
      user = create(:user)
      live = create(:api_token, user:, application:, use_refresh_token: true)
      expired = create(:api_token, user:, application:, use_refresh_token: true, expires_in: 1, created_at: 3.hours.ago)
      personal = create(:api_token, user:, expires_in: nil)

      user.lock!

      expect([live, expired, personal].each(&:reload)).to all(be_revoked)
    end

    it "revokes outstanding authorization codes and device codes" do
      user = create(:user)
      grant = Doorkeeper::AccessGrant.create!(application:, resource_owner_id: user.id, expires_in: 600, redirect_uri: application.redirect_uri, scopes: "read")
      device_grant = Doorkeeper::DeviceAuthorizationGrant::DeviceGrant.create!(application:, resource_owner_id: user.id, expires_in: 300, scopes: "read")

      user.lock!

      expect(grant.reload).to be_revoked
      expect(Doorkeeper::DeviceAuthorizationGrant::DeviceGrant.exists?(device_grant.id)).to be(false)
    end

    it "freezes every active card and leaves frozen and canceled ones alone" do
      user = create(:user)
      cardholder = create(:stripe_cardholder, user:)
      active_cards = create_list(:stripe_card, 2, :with_stripe_id, stripe_cardholder: cardholder, initially_activated: true)
      frozen_card = create(:stripe_card, :with_stripe_id, stripe_cardholder: cardholder, stripe_status: "inactive", initially_activated: true)
      canceled_card = create(:stripe_card, :with_stripe_id, stripe_cardholder: cardholder, stripe_status: "canceled")
      allow(User).to receive(:system_user).and_return(create(:user, email: User::SYSTEM_USER_EMAIL))

      active_cards.each do |card|
        expect(StripeService::Issuing::Card).to receive(:update).with(card.stripe_id, status: :inactive)
        allow(Stripe::Issuing::Card).to receive(:retrieve).with(id: card.stripe_id).and_return(
          Stripe::Issuing::Card.construct_from(id: card.stripe_id, status: "inactive", brand: "Visa", exp_month: 2, exp_year: 2030, last4: card.last4, type: "virtual", shipping: nil, spending_controls: { spending_limits: [] })
        )
      end

      user.lock!

      expect(active_cards.each(&:reload)).to all(be_frozen)
      expect(active_cards.map(&:last_frozen_by)).to all(eq(User.system_user))
      expect(frozen_card.reload.last_frozen_by).to be_nil
      expect(canceled_card.reload).to be_canceled
    end
  end

  describe "#unlock!" do
    it "unlocks" do
      user = create(:user, locked_at: Time.now)
      user.unlock!
      expect(user).not_to be_locked
    end
  end

  describe "#private" do
    describe "#namae" do
      context "when brackets in name" do
        it "can't parse the name" do
          user = build(:user, full_name: "Zach Latta [Dev]")

          expect(user).not_to be_valid
          expect(user.errors[:full_name]).not_to be_empty
        end
      end

      context "when parentheses" do
        it "can't parse the name" do
          user = build(:user, full_name: "Max (test) Wofford")

          expect(user).not_to be_valid
          expect(user.errors[:full_name]).not_to be_empty
        end
      end

      context "when emojis in name" do
        it "can't parse the name" do
          user = build(:user, full_name: "Melody ✨")

          expect(user).not_to be_valid
          expect(user.errors[:full_name]).not_to be_empty
        end
      end

      context "when a number" do
        it "can't parse the name" do
          user = build(:user, full_name: "5512700050241863")

          expect(user).not_to be_valid
          expect(user.errors[:full_name]).not_to be_empty
        end
      end
    end
  end

  describe "#pretend_is_not_admin" do
    it "is cleared on save for users without an admin role" do
      user = create(:user)
      user.pretend_is_not_admin = true

      user.save!

      expect(user.pretend_is_not_admin).to eq(false)
      expect(user.reload.pretend_is_not_admin).to eq(false)
    end

    it "is kept for auditors and admins" do
      auditor = create(:user, access_level: :auditor, pretend_is_not_admin: true)
      admin = create(:user, :make_admin, pretend_is_not_admin: true)

      expect(auditor.reload.pretend_is_not_admin).to eq(true)
      expect(admin.reload.pretend_is_not_admin).to eq(true)
    end

    it "is cleared when an admin is demoted" do
      admin = create(:user, :make_admin, pretend_is_not_admin: true)

      admin.update!(access_level: :user)

      expect(admin.reload.pretend_is_not_admin).to eq(false)
    end
  end

  describe "#use_two_factor_authentication" do
    it "cannot be disabled by admins" do
      user = create(:user, :make_admin, use_two_factor_authentication: true, phone_number: "+18556254225", phone_number_verified: true)

      expect(user.update(use_two_factor_authentication: false)).to eq(false)
      expect(user.errors[:use_two_factor_authentication]).to contain_exactly("cannot be disabled for admin accounts")
    end

    it "cannot be disabled by admins pretending not to be admins" do
      user = create(:user, :make_admin, use_two_factor_authentication: true, pretend_is_not_admin: true, phone_number: "+18556254225", phone_number_verified: true)

      expect(user.update(use_two_factor_authentication: false)).to eq(false)
      expect(user.errors[:use_two_factor_authentication]).to contain_exactly("cannot be disabled for admin accounts")
    end

    it "can be disabled by regular users" do
      user = create(:user, use_two_factor_authentication: true, phone_number: "+18556254225", phone_number_verified: true)

      expect(user.update(use_two_factor_authentication: false)).to eq(true)
    end

    it "can be enabled with a verified phone number" do
      user = create(:user, phone_number: "+18556254225")
      user.update!(phone_number_verified: true)

      expect(user.update(use_two_factor_authentication: true)).to eq(true)
    end

    it "cannot be enabled without any second factor" do
      user = create(:user)

      expect(user.update(use_two_factor_authentication: true)).to eq(false)
      expect(user.errors[:use_two_factor_authentication]).to contain_exactly("can not be enabled without a second authentication factor")
    end

    context "when a verified phone number is the only second factor" do
      let_it_be(:user) do
        user = create(:user, phone_number: "+18556254225")
        user.update_column(:phone_number_verified, true)
        user.update!(use_two_factor_authentication: true)
        user
      end

      it "blocks changing the phone number" do
        expect(user.update(phone_number: "+12025551234")).to eq(false)
        expect(user.errors[:phone_number]).to contain_exactly("can't be changed while it's your only second authentication factor. Add another factor or disable two-factor authentication first.")
        expect(user.reload.phone_number).to eq("18556254225")
        expect(user.phone_number_verified).to eq(true)
      end

      it "allows changing the phone number while disabling two-factor authentication" do
        expect(user.update(phone_number: "+12025551234", use_two_factor_authentication: false)).to eq(true)
        expect(user.reload.phone_number_verified).to eq(false)
      end

      it "allows changing the phone number once another factor exists" do
        User::Totp.create!(user:, aasm_state: "verified")
        user.reload

        expect(user.update(phone_number: "+12025551234")).to eq(true)
        expect(user.reload.phone_number_verified).to eq(false)
      end

      it "allows other profile changes" do
        expect(user.update(full_name: "New Name")).to eq(true)
      end

      it "reports the missing second factor when the phone number was never verified" do
        user.update_column(:phone_number_verified, false)
        user.reload

        expect(user.update(phone_number: "+12025551234")).to eq(false)
        expect(user.errors[:phone_number]).to be_empty
        expect(user.errors[:use_two_factor_authentication]).to contain_exactly("can not be enabled without a second authentication factor")
      end
    end
  end

  describe "#update_stripe_cardholder" do
    it "updates phone number on stripe cardholder when phone is verified" do
      user = create(:user, phone_number: "+18556254225", email: "old@example.com")
      cardholder = create(:stripe_cardholder, user:, stripe_phone_number: "0000000000", stripe_email: "old@example.com")
      # Set verified after creation since on_phone_number_update resets it during create
      user.update_column(:phone_number_verified, true)
      user.reload

      expect(StripeService::Issuing::Cardholder).to receive(:update)

      user.update!(email: "new@example.com")
      cardholder.reload

      expect(cardholder.stripe_email).to eq("new@example.com")
      expect(cardholder.stripe_phone_number).to eq("18556254225")
    end

    it "clears phone number on stripe cardholder when phone is not verified" do
      user = create(:user, phone_number: "+18556254225", phone_number_verified: true, email: "test@example.com")
      cardholder = create(:stripe_cardholder, user:, stripe_phone_number: "18556254225", stripe_email: "test@example.com")

      expect(StripeService::Issuing::Cardholder).to receive(:update)

      # Changing phone number triggers on_phone_number_update which sets phone_number_verified = false
      user.update!(phone_number: "+12025551234")
      cardholder.reload

      expect(cardholder.stripe_phone_number).to be_nil
    end

    it "does nothing when stripe cardholder has no stripe_id" do
      user = create(:user, phone_number: "+18556254225", phone_number_verified: true, email: "test@example.com")
      create(:stripe_cardholder, user:, stripe_id: nil, stripe_email: "test@example.com")

      expect(StripeService::Issuing::Cardholder).not_to receive(:update)

      user.update!(email: "new@example.com")
    end

    it "does nothing when user has no stripe cardholder" do
      user = create(:user, phone_number: "+18556254225", phone_number_verified: true)

      expect(StripeService::Issuing::Cardholder).not_to receive(:update)

      user.update!(email: "new@example.com")
    end

    it "triggers when phone_number_verified changes" do
      user = create(:user, phone_number: "+18556254225", phone_number_verified: false, email: "test@example.com")
      cardholder = create(:stripe_cardholder, user:, stripe_email: "test@example.com")

      expect(StripeService::Issuing::Cardholder).to receive(:update)

      user.update!(phone_number_verified: true)
      cardholder.reload

      expect(cardholder.stripe_phone_number).to eq("18556254225")
    end

    it "does not send a phone number outside +1/+44 to stripe even when verified" do
      user = create(:user, phone_number: "+919876543210", phone_number_verified: false, email: "test@example.com")
      cardholder = create(:stripe_cardholder, user:, stripe_email: "test@example.com")

      expect(StripeService::Issuing::Cardholder).to receive(:update).with(cardholder.stripe_id, hash_not_including(:phone_number))

      user.update!(phone_number_verified: true)
      cardholder.reload

      expect(cardholder.stripe_phone_number).to be_nil
    end

    it "clears a synced US number once the verified number is no longer on +1/+44" do
      user = create(:user, phone_number: "+18556254225", phone_number_verified: false, email: "test@example.com")
      cardholder = create(:stripe_cardholder, user:, stripe_phone_number: "18556254225", stripe_email: "test@example.com")
      user.update_column(:phone_number, "+919876543210")

      expect(StripeService::Issuing::Cardholder).to receive(:update).with(cardholder.stripe_id, hash_including(phone_number: ""))

      user.update!(phone_number_verified: true)
      cardholder.reload

      expect(cardholder.stripe_phone_number).to be_nil
    end
  end

  describe "#phone_number_for_stripe" do
    it "returns the phone number when it is verified and on a supported country code" do
      user = create(:user, phone_number: "+18556254225")
      user.update_column(:phone_number_verified, true)

      expect(user.phone_number_for_stripe).to eq("18556254225")
    end

    it "returns nil when the phone number is not verified" do
      user = create(:user, phone_number: "+18556254225", phone_number_verified: false)

      expect(user.phone_number_for_stripe).to be_nil
    end

    it "returns nil when the phone number is outside +1/+44" do
      user = create(:user, phone_number: "+919876543210")
      user.update_column(:phone_number_verified, true)

      expect(user.phone_number_for_stripe).to be_nil
    end

    it "returns nil when there is no phone number" do
      user = create(:user, phone_number: nil, phone_number_verified: true)

      expect(user.phone_number_for_stripe).to be_nil
    end
  end

  describe "#on_phone_number_update" do
    it "resets phone_number_verified when phone number changes" do
      user = create(:user, phone_number: "+18556254225", phone_number_verified: true)

      expect(StripeService::Issuing::Cardholder).not_to receive(:update)

      user.update!(phone_number: "+12025551234")

      expect(user.phone_number_verified).to eq(false)
    end
  end

  describe "phone number change activities" do
    around do |example|
      PublicActivity.with_tracking { example.run }
    end

    def phone_activities
      PublicActivity::Activity.where(key: "user.phone_changed")
    end

    it "logs an added number with its last four digits" do
      user = create(:user, phone_number: nil)

      user.update!(phone_number: "+18556254225")

      activity = phone_activities.sole
      expect(activity.trackable).to eq(user)
      expect(activity.owner).to eq(user)
      expect(activity.recipient).to eq(user)
      expect(activity.event_id).to be_nil
      expect(activity.parameters).to eq("change" => "added", "last_four" => "4225")
    end

    it "logs a changed number with only the new number's last four digits" do
      user = create(:user, phone_number: "+18556254225")

      user.update!(phone_number: "+14155550123")

      activity = phone_activities.sole
      expect(activity.parameters).to eq("change" => "changed", "last_four" => "0123")
      expect(activity.parameters.values.join).not_to include("4155550123", "8556254225")
    end

    it "logs a removed number without storing any number" do
      user = create(:user, phone_number: "+18556254225")

      user.update!(phone_number: nil)

      expect(phone_activities.sole.parameters).to eq("change" => "removed")
    end

    it "treats clearing the number to a blank string as a removal" do
      user = create(:user, phone_number: "+18556254225")

      user.update!(phone_number: "")

      expect(phone_activities.sole.parameters).to eq("change" => "removed")
    end

    it "logs nothing when a blank number becomes nil" do
      user = create(:user)
      user.update_column(:phone_number, "")

      user.update!(phone_number: nil)

      expect(phone_activities).to be_empty
    end

    it "logs nothing when the number is set at signup" do
      create(:user, phone_number: "+18556254225")

      expect(phone_activities).to be_empty
    end

    it "logs nothing when other fields change" do
      user = create(:user, phone_number: "+18556254225")

      user.update!(full_name: "New Name")

      expect(phone_activities).to be_empty
    end

    it "logs nothing when the same number is verified" do
      user = create(:user, phone_number: "+18556254225")

      user.update!(phone_number_verified: true)

      expect(phone_activities).to be_empty
    end

    it "logs nothing when the same number is saved again" do
      user = create(:user, phone_number: "+18556254225")

      user.update!(phone_number: "+18556254225")

      expect(phone_activities).to be_empty
    end

    it "logs nothing when only the number's formatting changes" do
      user = create(:user)
      user.update_column(:phone_number, "18556254225")

      user.update!(phone_number: "+1 (855) 625-4225")

      expect(phone_activities).to be_empty
    end

    it "logs each change separately" do
      user = create(:user, phone_number: nil)

      user.update!(phone_number: "+18556254225")
      user.update!(phone_number: "+14155550123")
      user.update!(phone_number: nil)

      expect(phone_activities.order(:id).map { |a| a.parameters["change"] }).to eq(%w[added changed removed])
    end

    it "credits the user PaperTrail says made the change" do
      admin = create(:user, :make_admin)
      user = create(:user, phone_number: "+18556254225")

      PaperTrail.request(whodunnit: admin.id.to_s) do
        user.update!(phone_number: "+14155550123")
      end

      activity = phone_activities.sole
      expect(activity.owner).to eq(admin)
      expect(activity.recipient).to eq(user)
    end

    it "falls back to the user when PaperTrail's actor isn't a user" do
      user = create(:user, phone_number: "+18556254225")

      PaperTrail.request(whodunnit: "Rails console") do
        user.update!(phone_number: "+14155550123")
      end

      expect(phone_activities.sole.owner).to eq(user)
    end

    it "falls back to the user when PaperTrail's actor no longer exists" do
      user = create(:user, phone_number: "+18556254225")

      PaperTrail.request(whodunnit: (User.maximum(:id) + 1).to_s) do
        user.update!(phone_number: "+14155550123")
      end

      expect(phone_activities.sole.owner).to eq(user)
    end

    it "rolls back with the change" do
      user = create(:user, phone_number: "+18556254225")

      ActiveRecord::Base.transaction do
        user.update!(phone_number: "+14155550123")
        raise ActiveRecord::Rollback
      end

      expect(phone_activities).to be_empty
    end

    it "is logged even when the user is saved again in the same transaction" do
      user = create(:user, phone_number: "+18556254225")

      ActiveRecord::Base.transaction do
        user.update!(phone_number: "+14155550123")
        user.update!(full_name: "New Name")
      end

      expect(phone_activities.sole.parameters["change"]).to eq("changed")
    end

    it "only appears in the user's own feed" do
      event = create(:event)
      user = create(:user, phone_number: "+18556254225")
      create(:organizer_position, user:, event:)

      user.update!(phone_number: "+14155550123")

      activity = phone_activities.sole
      expect(PublicActivity::Activity.for_user(user)).to include(activity)
      expect(PublicActivity::Activity.for_event(event)).not_to include(activity)
      expect(PublicActivity::Activity.for_user(create(:user))).not_to include(activity)
    end
  end

  describe "security configuration change emails" do
    describe "phone_number changes" do
      it "does not send an email when phone_number changes from nil to a value (signup)" do
        user = create(:user, phone_number: nil)

        expect {
          user.update!(phone_number: "+18556254225")
        }.not_to have_enqueued_mail(User::SecurityMailer, :security_configuration_changed)
      end

      it "sends an email when phone_number changes from one value to another" do
        user = create(:user, phone_number: "+18556254225")

        expect {
          user.update!(phone_number: "+14155550123")
        }.to have_enqueued_mail(User::SecurityMailer, :security_configuration_changed)
      end

      it "does not send an email when phone_number changes from a value to nil" do
        user = create(:user, phone_number: "+18556254225")

        expect {
          user.update!(phone_number: nil)
        }.not_to have_enqueued_mail(User::SecurityMailer, :security_configuration_changed)
      end

      it "does not send an email when phone_number is not changed" do
        user = create(:user, phone_number: "+18556254225")

        expect {
          user.update!(full_name: "New Name")
        }.not_to have_enqueued_mail(User::SecurityMailer, :security_configuration_changed)
      end
    end

    describe "use_two_factor_authentication changes" do
      it "sends an email when two-factor authentication is enabled" do
        user = create(:user, phone_number: "+18556254225")
        user.update!(phone_number_verified: true)

        expect {
          user.update!(use_two_factor_authentication: true)
        }.to have_enqueued_mail(User::SecurityMailer, :security_configuration_changed)
      end

      it "sends an email when two-factor authentication is disabled" do
        user = create(:user, phone_number: "+18556254225")
        user.update!(phone_number_verified: true)
        user.update!(use_two_factor_authentication: true)

        expect {
          user.update!(use_two_factor_authentication: false)
        }.to have_enqueued_mail(User::SecurityMailer, :security_configuration_changed)
      end

      it "does not send an email when use_two_factor_authentication is not changed" do
        user = create(:user, phone_number: "+18556254225")
        user.update!(phone_number_verified: true)
        user.update!(use_two_factor_authentication: true)

        expect {
          user.update!(full_name: "New Name")
        }.not_to have_enqueued_mail(User::SecurityMailer, :security_configuration_changed)
      end
    end
  end

  describe "payout methods" do
    let_it_be(:user) { create(:user) }

    def build_ach
      LegalEntity::PayoutMethod::AchTransfer.new(account_number: "12345678", routing_number: "021000021")
    end

    describe "#personal_legal_entity" do
      it "returns the user's person-type legal entity" do
        expect(user.personal_legal_entity).to be_present
        expect(user.personal_legal_entity).to be_person
      end

      it "returns the person entity, never a business entity the user also belongs to" do
        business = create(:legal_entity, :business)
        user.legal_entity_users.create!(legal_entity: business)

        expect(user.reload.personal_legal_entity).to be_person
        expect(user.personal_legal_entity).not_to eq(business)
      end

      it "ignores archived person entities" do
        original = user.personal_legal_entity
        original.archive!
        replacement = create(:legal_entity, :person, name: user.full_name)
        user.legal_entity_users.create!(legal_entity: replacement)

        expect(user.reload.personal_legal_entity).to eq(replacement)
      end
    end

    describe "#person_legal_entity_user" do
      it "returns the join row for the person-type legal entity" do
        create(:legal_entity, :business).tap { |b| user.legal_entity_users.create!(legal_entity: b) }

        expect(user.reload.person_legal_entity_user).to eq(
          user.legal_entity_users.find_by(legal_entity: user.personal_legal_entity)
        )
        expect(user.person_legal_entity_user.legal_entity).to be_person
      end
    end

    describe "#default_payout_method" do
      it "is nil when no default payout method exists" do
        expect(user.default_payout_method).to be_nil
        expect(user.default_payout_method&.details).to be_nil
      end

      it "returns the person entity's default payout method and its details" do
        pm = user.personal_legal_entity.payout_methods.create!(default: true, details: build_ach)

        expect(user.default_payout_method).to eq(pm)
        expect(user.default_payout_method.details).to eq(pm.details)
        expect(user.default_payout_method.details).to be_a(LegalEntity::PayoutMethod::AchTransfer)
      end
    end
  end

  describe "#unassociated_payments_received" do
    let_it_be(:user) { create(:user) }

    it "includes pending payments to a payee with the user's email and no legal entity" do
      payment = create(:payment, payee: create(:payee, legal_entity: nil, email: user.email))

      expect(user.unassociated_payments_received).to contain_exactly(payment)
    end

    it "includes pending payments to a payee with the user's email and a managed legal entity" do
      event = create(:event)
      managed = create(:legal_entity, managing_event: event)
      payment = create(:payment, payee: create(:payee, event:, legal_entity: managed, email: user.email))

      expect(user.unassociated_payments_received).to contain_exactly(payment)
    end

    it "excludes payments to a payee with an unmanaged legal entity" do
      create(:payment, payee: create(:payee, email: user.email))

      expect(user.unassociated_payments_received).to be_empty
    end

    it "excludes payments to a payee with a different email" do
      create(:payment, payee: create(:payee, legal_entity: nil))

      expect(user.unassociated_payments_received).to be_empty
    end
  end

  describe "security configuration change emails" do
    describe "phone_number changes" do
      it "does not send an email when phone_number changes from nil to a value (signup)" do
        user = create(:user, phone_number: nil)

        expect {
          user.update!(phone_number: "+18556254225")
        }.not_to have_enqueued_mail(User::SecurityMailer, :security_configuration_changed)
      end

      it "sends an email when phone_number changes from one value to another" do
        user = create(:user, phone_number: "+18556254225")

        expect {
          user.update!(phone_number: "+14155550123")
        }.to have_enqueued_mail(User::SecurityMailer, :security_configuration_changed)
      end

      it "sends an email when the user clears their own phone_number" do
        user = create(:user, phone_number: "+18556254225")

        expect {
          user.update!(phone_number: nil)
        }.to have_enqueued_mail(User::SecurityMailer, :security_configuration_changed)
          .with(user:, change: "Phone number was removed")
      end

      it "sends an admin-initiated email when an impersonating admin clears the phone_number" do
        admin = create(:user, :make_admin)
        user = create(:user, phone_number: "+18556254225")
        Current.session = build(:user_session, user:, impersonated_by: admin)

        expect {
          user.update!(phone_number: nil)
        }.to have_enqueued_mail(User::SecurityMailer, :security_configuration_changed)
          .with(user:, change: "Phone number was removed by HCB support")
      ensure
        Current.session = nil
      end

      it "does not send an email when phone_number is not changed" do
        user = create(:user, phone_number: "+18556254225")

        expect {
          user.update!(full_name: "New Name")
        }.not_to have_enqueued_mail(User::SecurityMailer, :security_configuration_changed)
      end
    end

    describe "use_sms_auth changes" do
      it "sends an email when SMS authentication is enabled" do
        user = create(:user, phone_number: "+18556254225", phone_number_verified: true)

        expect {
          user.update!(use_sms_auth: true)
        }.to have_enqueued_mail(User::SecurityMailer, :security_configuration_changed)
      end

      it "sends an email when SMS authentication is disabled" do
        user = create(:user, phone_number: "+18556254225", phone_number_verified: true)
        user.update!(use_sms_auth: true)

        expect {
          user.update!(use_sms_auth: false)
        }.to have_enqueued_mail(User::SecurityMailer, :security_configuration_changed)
      end

      it "does not send an email when use_sms_auth is not changed" do
        user = create(:user, phone_number: "+18556254225", phone_number_verified: true)
        user.update!(use_sms_auth: true)

        expect {
          user.update!(full_name: "New Name")
        }.not_to have_enqueued_mail(User::SecurityMailer, :security_configuration_changed)
      end
    end

    describe "use_two_factor_authentication changes" do
      it "sends an email when two-factor authentication is enabled" do
        user = create(:user, phone_number: "+18556254225", phone_number_verified: true)
        user.update!(use_sms_auth: true)

        expect {
          user.update!(use_two_factor_authentication: true)
        }.to have_enqueued_mail(User::SecurityMailer, :security_configuration_changed)
      end

      it "sends an email when two-factor authentication is disabled" do
        user = create(:user, phone_number: "+18556254225", phone_number_verified: true)
        user.update!(use_sms_auth: true)
        user.update!(use_two_factor_authentication: true)

        expect {
          user.update!(use_two_factor_authentication: false)
        }.to have_enqueued_mail(User::SecurityMailer, :security_configuration_changed)
      end

      it "does not send an email when use_two_factor_authentication is not changed" do
        user = create(:user, phone_number: "+18556254225", phone_number_verified: true)
        user.update!(use_sms_auth: true)
        user.update!(use_two_factor_authentication: true)

        expect {
          user.update!(full_name: "New Name")
        }.not_to have_enqueued_mail(User::SecurityMailer, :security_configuration_changed)
      end
    end
  end

  describe ".search_name" do
    it "finds user by ID" do
      user = create(:user)

      results = User.search_name(user.id.to_s)

      expect(results).to include(user)
    end

    it "returns empty results for non-matching ID" do
      create(:user)

      results = User.search_name("999999999")

      expect(results).to be_empty
    end
  end

  describe "activity" do
    let_it_be(:user) { create(:user) }

    it "counts usage of trusted OAuth apps (e.g. the mobile app) as activity" do
      trusted_app = Doorkeeper::Application.create!(name: "Trusted App", redirect_uri: "https://hcb.hackclub.com", trusted: true, owner: create(:user))
      create(:api_token, user:, application: trusted_app, last_used_at: 1.day.ago)

      expect(User.active).to include(user)
      expect(user.last_seen_at).to be_within(1.second).of(1.day.ago)
    end

    it "does not count usage of untrusted OAuth apps as activity" do
      untrusted_app = Doorkeeper::Application.create!(name: "Untrusted App", redirect_uri: "https://hcb.hackclub.com", owner: create(:user))
      create(:api_token, user:, application: untrusted_app, last_used_at: 1.day.ago)

      expect(User.active).not_to include(user)
      expect(user.last_seen_at).to be_nil
    end
  end
end
