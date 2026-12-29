# frozen_string_literal: true

require "rails_helper"

RSpec.describe User::ReceiptEmail, type: :model do
  let(:user) { create(:user, email: "primary@example.com") }

  it "rejects duplicates, HCB Receipt Bin addresses, and exceeding MAX_PER_USER" do
    user.receipt_emails.create!(email: "work@example.org")
    expect(user.receipt_emails.build(email: "WORK@example.org")).not_to be_valid

    %w[receipts@hackclub.com receipts@hcb.gg fox.1234@hcb.gg].each do |addr|
      expect(user.receipt_emails.build(email: addr)).not_to be_valid
    end

    (User::ReceiptEmail::MAX_PER_USER - 1).times { |i| user.receipt_emails.create!(email: "alt#{i}@example.org") }
    expect(user.receipt_emails.build(email: "extra@example.org")).not_to be_valid
  end

  it "prevents enumeration on create and only rejects claims by verified accounts on verify" do
    other = create(:user, email: "other@example.org", verified: true)
    other.receipt_emails.create!(email: "shared@example.org", verified_at: Time.current)
    create(:user, email: "shadow@example.org", verified: false)

    # Creating unverified records succeeds regardless of existing accounts.
    taken_secondary = user.receipt_emails.create!(email: "shared@example.org")
    shadow_secondary = user.receipt_emails.create!(email: "shadow@example.org")

    expect { taken_secondary.verify! }.to raise_error(ActiveRecord::RecordInvalid)
    expect(taken_secondary.reload).to be_pending

    # Unverified shadow users do not block verification.
    expect(shadow_secondary.verify!).to be(true)
    expect(shadow_secondary.reload).to be_verified
  end

  it "prefers verified receipt emails over unverified shadow users and clears stale claims when verified" do
    secondary = user.receipt_emails.create!(email: "work@example.org", verified_at: Time.current)
    shadow = create(:user, email: "work@example.org", verified: false)
    unclaimed_shadow = create(:user, email: "shadow-only@example.org", verified: false)

    expect(User.find_by_receipt_email("  WORK@Example.ORG ")).to eq(user)
    expect(User.find_by_receipt_email("shadow-only@example.org")).to eq(unclaimed_shadow)

    # Once the shadow user verifies that email, it takes precedence and clears the stale secondary row.
    shadow.update!(verified: true)
    expect(User::ReceiptEmail.exists?(secondary.id)).to be(false)
    expect(User.find_by_receipt_email("work@example.org")).to eq(shadow)

    # Switching a verified user's primary email also clears matching secondary entries.
    reassigned = user.receipt_emails.create!(email: "reassigned@example.org", verified_at: Time.current)
    shadow.update!(email: "reassigned@example.org")
    expect(User::ReceiptEmail.exists?(reassigned.id)).to be(false)
  end
end
