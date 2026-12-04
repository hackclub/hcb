# frozen_string_literal: true

require "rails_helper"

RSpec.describe StripeCardPolicy, type: :policy do
  let(:event) { create(:event) }
  let(:cardholder_user) { create(:user) }
  let(:manager) { create(:user) }
  let(:stripe_cardholder) { create(:stripe_cardholder, user: cardholder_user) }
  let(:original) { create(:stripe_card, :with_stripe_id, event:, stripe_cardholder:, initially_activated: true) }
  # Ordered to replace the original, and still in the mail
  let(:replacement) do
    create(:stripe_card, :with_stripe_id, event:, stripe_cardholder:, replacement_for: original, replacement_reason: "damaged", stripe_status: "inactive")
  end

  before do
    create(:organizer_position, event:, user: cardholder_user, role: :member)
    create(:organizer_position, event:, user: manager, role: :manager)
  end

  describe "#replace?" do
    it "lets the cardholder replace an activated card" do
      expect(described_class.new(cardholder_user, original).replace?).to be(true)
    end

    # Activating a replacement of the replacement would cancel only the
    # replacement, leaving the original's card number active
    it "doesn't let an unactivated replacement be replaced as damaged" do
      expect(described_class.new(cardholder_user, replacement).replace?).to be(false)
      expect(described_class.new(manager, replacement).replace?).to be(false)
    end
  end

  describe "replacing a card that carries a manager's freeze" do
    before { original.update!(stripe_status: "inactive", last_frozen_by: manager) }

    it "doesn't let the cardholder escape the freeze through an unactivated replacement" do
      expect(described_class.new(cardholder_user, replacement).replace_lost_or_stolen?).to be(false)
    end

    it "lets the cardholder replace it if they froze it themselves" do
      original.update!(last_frozen_by: cardholder_user)

      expect(described_class.new(cardholder_user, replacement).replace_lost_or_stolen?).to be(true)
    end

    it "lets the cardholder replace once the freeze is lifted" do
      original.update!(stripe_status: "active")

      expect(described_class.new(cardholder_user, replacement).replace_lost_or_stolen?).to be(true)
    end
  end

  it "treats a card frozen with no record of who froze it as frozen by the system" do
    create(:user, id: User::SYSTEM_USER_ID)
    original.update!(stripe_status: "inactive", last_frozen_by: nil)

    expect(described_class.new(cardholder_user, original).replace_lost_or_stolen?).to be(false)
  end
end
