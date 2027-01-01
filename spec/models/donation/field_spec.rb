# frozen_string_literal: true

require "rails_helper"

RSpec.describe Donation::Field, type: :model do
  let(:event) { create(:event) }

  it "is valid" do
    expect(build(:donation_field, event:)).to be_valid
  end

  it "tidies its label and options" do
    field = create(:donation_field, event:, label: "  Which   school? ", options: [" Lincoln  High ", "", "lincoln high", "Roosevelt High", nil])

    expect(field.label).to eq("Which school?")
    expect(field.reload.options).to eq(["Lincoln High", "Roosevelt High"])
  end

  it "needs a label" do
    expect(build(:donation_field, event:, label: " ")).not_to be_valid
    expect(build(:donation_field, event:, label: "a" * (described_class::MAX_LABEL_LENGTH + 1))).not_to be_valid
  end

  it "needs at least two options, counted after tidying" do
    expect(build(:donation_field, event:, options: [])).not_to be_valid
    expect(build(:donation_field, event:, options: nil)).not_to be_valid
    expect(build(:donation_field, event:, options: ["Lincoln High", "LINCOLN HIGH", " "])).not_to be_valid
  end

  it "limits how many options there are and how long each is" do
    too_many = Array.new(described_class::MAX_OPTIONS + 1) { |n| "Option #{n}" }
    expect(build(:donation_field, event:, options: too_many)).not_to be_valid
    expect(build(:donation_field, event:, options: too_many.first(described_class::MAX_OPTIONS))).to be_valid

    expect(build(:donation_field, event:, options: ["Yes", "a" * (described_class::MAX_OPTION_LENGTH + 1)])).not_to be_valid
  end

  describe "labels" do
    before { create(:donation_field, event:, label: "School") }

    it "can't repeat within an organization, whatever the case" do
      field = build(:donation_field, event:, label: "school")

      expect(field).not_to be_valid
      expect(field.errors[:label]).to include("is already used by another field")
    end

    it "can repeat across organizations" do
      expect(build(:donation_field, label: "School")).to be_valid
    end

    it "can be reused once the other field is deleted" do
      event.donation_fields.first.destroy

      expect(build(:donation_field, event:, label: "School")).to be_valid
    end
  end

  describe "the limit per organization" do
    before { create_list(:donation_field, described_class::MAX_PER_EVENT, event:) }

    it "stops another field from being added" do
      field = build(:donation_field, event:)

      expect(field).not_to be_valid
      expect(field.errors[:base]).to include("Organization can only have #{described_class::MAX_PER_EVENT} custom donation fields")
    end

    it "doesn't stop the existing ones from being edited" do
      expect(event.donation_fields.last.update(required: true)).to be(true)
    end

    it "doesn't count deleted fields" do
      event.donation_fields.first.destroy

      expect(build(:donation_field, event:)).to be_valid
    end
  end

  it "is soft-deleted, and leaves the organization's fields when it is" do
    field = create(:donation_field, event:)

    field.destroy

    expect(event.donation_fields.reload).to be_empty
    expect(described_class.with_deleted.find(field.id).deleted_at).to be_present
  end

  it "lists an organization's fields in the order they were added" do
    first = create(:donation_field, event:, created_at: 2.days.ago)
    second = create(:donation_field, event:, created_at: 1.day.ago)

    expect(event.donation_fields).to eq([first, second])
  end
end
