# frozen_string_literal: true

require "rails_helper"

RSpec.describe Donation::FieldResponses do
  let(:event) { create(:event) }
  let!(:school) { create(:donation_field, event:, label: "School", options: ["Lincoln High", "Roosevelt High"], required: true) }
  let!(:shirt) { create(:donation_field, event:, label: "Shirt size", options: %w[S M L]) }

  def build_donation(**attributes)
    build(:donation, event:, **attributes)
  end

  def build_recurring_donation(**attributes)
    RecurringDonation.new(event:, name: "Jane Smith", email: "jane@example.com", amount: 25_00, stripe_subscription_id: "sub_#{SecureRandom.alphanumeric(10)}", stripe_customer_id: "cus_test", stripe_status: "incomplete", **attributes)
  end

  shared_examples "a record the donation form creates" do
    it "stores the donor's answers next to the label they were asked under" do
      record = build_record(field_answers: { school.hashid => "Lincoln High", shirt.hashid => "M" })
      record.save!

      expect(record.reload.field_responses).to eq(
        [
          { "field_id" => school.id, "label" => "School", "value" => "Lincoln High" },
          { "field_id" => shirt.id, "label" => "Shirt size", "value" => "M" },
        ]
      )
    end

    it "leaves out optional fields the donor skipped" do
      record = build_record(field_answers: { school.hashid => "Roosevelt High", shirt.hashid => " " })
      record.save!

      expect(record.reload.field_responses).to eq([{ "field_id" => school.id, "label" => "School", "value" => "Roosevelt High" }])
    end

    it "keeps saying what the donor saw after the field is renamed or deleted" do
      record = build_record(field_answers: { school.hashid => "Lincoln High" })
      record.save!

      school.update!(label: "Campus", options: ["North", "South"])
      school.destroy

      expect(record.reload.field_responses).to eq([{ "field_id" => school.id, "label" => "School", "value" => "Lincoln High" }])
    end

    it "asks for required fields that weren't answered" do
      [{}, { school.hashid => "" }, { shirt.hashid => "M" }].each do |field_answers|
        record = build_record(field_answers:)

        expect(record).not_to be_valid
        expect(record.errors[:base]).to eq(["Please choose an option for “School”"])
      end
    end

    it "asks for required fields when the form sent no answers at all" do
      record = build_record

      expect(record).not_to be_valid
      expect(record.errors[:base]).to eq(["Please choose an option for “School”"])
    end

    it "turns down an answer that isn't one of the field's options" do
      record = build_record(field_answers: { school.hashid => "Hogwarts" })

      expect(record).not_to be_valid
      expect(record.errors[:base]).to eq(["“Hogwarts” isn't an option for “School”"])
    end

    it "remembers what was submitted, so the form can show it again" do
      record = build_record(field_answers: { school.hashid => "Hogwarts", shirt.hashid => "M" })
      record.valid?

      expect(record.field_answer(school)).to eq("Hogwarts")
      expect(record.field_answer(shirt)).to eq("M")
    end

    it "ignores answers to fields that aren't the organization's" do
      elsewhere = create(:donation_field, label: "Team", options: %w[Red Blue])
      deleted = create(:donation_field, event:, label: "Grade", options: %w[9 10]).tap(&:destroy)

      record = build_record(field_answers: { school.hashid => "Lincoln High", elsewhere.hashid => "Red", deleted.hashid => "9", "nonsense" => "x" })
      record.save!

      expect(record.reload.field_responses).to eq([{ "field_id" => school.id, "label" => "School", "value" => "Lincoln High" }])
    end

    it "ignores answers that aren't a hash" do
      record = build_record(field_answers: "Lincoln High")

      expect(record.field_answers).to eq({})
      expect(record).not_to be_valid
    end

    it "has no responses when the organization asks nothing" do
      record = build_record(event: create(:event))
      record.save!

      expect(record.reload.field_responses).to eq([])
      expect(record.read_attribute(:field_responses)).to be_nil
    end

    it "doesn't ask again when the record is saved later" do
      record = build_record(field_answers: { school.hashid => "Lincoln High" })
      record.save!
      create(:donation_field, event:, label: "Grade", options: %w[9 10], required: true)

      expect(record.reload).to be_valid
      expect(record.field_responses.pluck("label")).to eq(["School"])
    end
  end

  describe Donation do
    # Not DonationSupport's stub, which insists that Stripe is reached: half of
    # these examples are about the donations that never get that far.
    before do
      allow(StripeService::Customer).to receive(:create).and_return(Stripe::Customer.construct_from(id: "cus_test"))
      allow(StripeService::PaymentIntent).to receive(:create).and_return(
        Stripe::PaymentIntent.construct_from(id: "pi_test", amount: 12_34, amount_received: 0, status: "processing", client_secret: "pi_test_secret")
      )
    end

    def build_record(**attributes) = build_donation(**attributes)

    it_behaves_like "a record the donation form creates"

    it "doesn't create a payment intent for a donor who skipped a required field" do
      expect(build_donation.save).to be(false)

      expect(StripeService::Customer).not_to have_received(:create)
      expect(StripeService::PaymentIntent).not_to have_received(:create)
    end

    it "doesn't ask custom fields of a donation taken in person" do
      donation = build_donation(in_person: true, email: nil)
      donation.save!

      expect(donation.field_responses).to eq([])
    end

    it "keeps the answers a monthly donation's charge is given, and asks for none" do
      recurring_donation = build_recurring_donation(field_answers: { school.hashid => "Lincoln High" })
      recurring_donation.save!
      create(:donation_field, event:, label: "Grade", options: %w[9 10], required: true)

      charge = recurring_donation.donations.create!(event:, amount: 25_00, field_responses: recurring_donation.field_responses)

      expect(charge.reload.field_responses).to eq([{ "field_id" => school.id, "label" => "School", "value" => "Lincoln High" }])
    end
  end

  describe RecurringDonation do
    def build_record(**attributes) = build_recurring_donation(**attributes)

    it_behaves_like "a record the donation form creates"

    it "doesn't create a subscription for a donor who skipped a required field" do
      expect(StripeService::Customer).not_to receive(:create)
      expect(StripeService::Subscription).not_to receive(:create)

      expect(build_recurring_donation(stripe_subscription_id: nil).save).to be(false)
    end
  end
end
