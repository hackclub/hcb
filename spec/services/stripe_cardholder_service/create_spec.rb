# frozen_string_literal: true

require "rails_helper"

RSpec.describe StripeCardholderService::Create do
  let_it_be(:event) { create(:event) }
  let(:ip_address) { "127.0.0.1" }

  describe "#run" do
    it "raises when phone number is not verified", skip: "the verified phone number requirement is temporarily disabled" do
      user = create(:user, phone_number: "+18556254225", phone_number_verified: false)

      service = described_class.new(current_user: user, ip_address:, event_id: event.id)

      expect { service.run }.to raise_error(ArgumentError, /phone number must be verified/)
    end

    it "sends a verified US phone number to Stripe" do
      user = create(:user, phone_number: "+18556254225")
      user.update_column(:phone_number_verified, true)
      allow(StripeService::Issuing::Cardholder).to receive(:update)

      expect(StripeService::Issuing::Cardholder).to receive(:create)
        .with(hash_including(phone_number: "18556254225"))
        .and_return(double(id: "ich_123"))

      cardholder = described_class.new(current_user: user, ip_address:, event_id: event.id).run

      expect(cardholder.stripe_phone_number).to eq("18556254225")
    end

    it "sends a verified GB phone number to Stripe" do
      user = create(:user, phone_number: "+442079460000")
      user.update_column(:phone_number_verified, true)
      allow(StripeService::Issuing::Cardholder).to receive(:update)

      expect(StripeService::Issuing::Cardholder).to receive(:create)
        .with(hash_including(phone_number: "442079460000"))
        .and_return(double(id: "ich_123"))

      cardholder = described_class.new(current_user: user, ip_address:, event_id: event.id).run

      expect(cardholder.stripe_phone_number).to eq("442079460000")
    end

    it "does not send a phone number outside +1/+44 to Stripe" do
      user = create(:user, phone_number: "+919876543210")
      user.update_column(:phone_number_verified, true)
      allow(StripeService::Issuing::Cardholder).to receive(:update)

      expect(StripeService::Issuing::Cardholder).to receive(:create)
        .with(hash_including(phone_number: nil))
        .and_return(double(id: "ich_123"))

      cardholder = described_class.new(current_user: user, ip_address:, event_id: event.id).run

      expect(cardholder.stripe_phone_number).to be_nil
    end

    it "raises a non-Latin error before reaching Stripe when the preferred name isn't Latin" do
      user = create(:user, phone_number: "+18556254225")
      user.update_columns(phone_number_verified: true, preferred_name: "小明")

      expect(StripeService::Issuing::Cardholder).not_to receive(:create)

      expect { described_class.new(current_user: user, ip_address:, event_id: event.id).run }
        .to raise_error(Errors::StripeInvalidNameError, /preferred name has non-Latin characters/)
      expect(StripeCardholder.where(user:)).to be_empty
    end

    it "blames the legal name when there's no preferred name" do
      user = create(:user, phone_number: "+18556254225")
      user.update_columns(phone_number_verified: true, full_name: "李 Smith")

      expect(StripeService::Issuing::Cardholder).not_to receive(:create)

      expect { described_class.new(current_user: user, ip_address:, event_id: event.id).run }
        .to raise_error(Errors::StripeInvalidNameError, /legal name has non-Latin characters \(李\)/)
    end

    it "raises before reaching Stripe when the name has characters Stripe won't print" do
      user = create(:user, phone_number: "+18556254225")
      user.update_columns(phone_number_verified: true, preferred_name: "Demon Slayer 69")

      expect(StripeService::Issuing::Cardholder).not_to receive(:create)

      expect { described_class.new(current_user: user, ip_address:, event_id: event.id).run }
        .to raise_error(Errors::StripeInvalidNameError, /preferred name can't be used on cards/)
      expect(StripeCardholder.where(user:)).to be_empty
    end

    describe "the name sent to Stripe" do
      let(:user) do
        create(:user, phone_number: "+18556254225", full_name: "Dead Name").tap { |user| user.update_column(:phone_number_verified, true) }
      end

      def expect_name_sent(name)
        allow(StripeService::Issuing::Cardholder).to receive(:update)
        expect(StripeService::Issuing::Cardholder).to receive(:create)
          .with(hash_including(name:, individual: hash_including(first_name: "Dead", last_name: "Name")))
          .and_return(double(id: "ich_123"))

        cardholder = described_class.new(current_user: user, ip_address:, event_id: event.id).run

        expect(cardholder.stripe_name).to eq(name)
        expect(user.reload.name_on_cards).to eq(name)
        expect(user.card_name_finalized?).to be(true)
      end

      it "is the card name when there is one" do
        user.update!(preferred_name: "Demon Slayer", card_name: "Fiona H")
        expect_name_sent("Fiona H")
      end

      it "is the preferred name otherwise" do
        user.update!(preferred_name: "Fiona Hackworth")
        expect_name_sent("Fiona Hackworth")
      end

      it "is never the legal name when the preferred name is too long" do
        user.update!(preferred_name: "Alexandria Montgomery-Smith")
        expect_name_sent("Alexandria M")
      end

      it "is the legal name without a preferred one" do
        expect_name_sent("Dead Name")
      end
    end
  end
end
