# frozen_string_literal: true

require "rails_helper"

RSpec.describe Maintenance::ConvertIsoWiseRecipientBirthdaysTask do
  def payout_method_with_birthday(birthday)
    details = create(:wise_transfer_payout_method_details)
    # Skips validation, since some of these are the bad values older records can hold
    details.recipient_birthday = birthday
    details.save!(validate: false)
    details
  end

  def stored_birthday(details)
    LegalEntity::PayoutMethod::WiseTransfer.find(details.id).recipient_birthday
  end

  it "rewrites an ISO birthday as MM/DD/YYYY" do
    details = payout_method_with_birthday("1990-01-15")

    described_class.process(details)

    expect(stored_birthday(details)).to eq("01/15/1990")
  end

  it "leaves an MM/DD/YYYY birthday alone" do
    details = payout_method_with_birthday("01/15/1990")

    expect { described_class.process(details) }.not_to(change { details.reload.updated_at })
    expect(stored_birthday(details)).to eq("01/15/1990")
  end

  it "leaves an ISO-shaped value that isn't a real date alone" do
    details = payout_method_with_birthday("1990-13-45")

    described_class.process(details)

    expect(stored_birthday(details)).to eq("1990-13-45")
  end

  it "skips a method with no birthday" do
    details = payout_method_with_birthday(nil)

    described_class.process(details)

    expect(stored_birthday(details)).to be_nil
  end

  it "converts a method that's missing some other required field" do
    details = payout_method_with_birthday("1990-01-15")
    details.update_columns(address_line1: nil)

    described_class.process(details)

    expect(stored_birthday(details)).to eq("01/15/1990")
  end
end
