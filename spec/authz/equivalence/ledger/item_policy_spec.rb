# frozen_string_literal: true

require "rails_helper"

RSpec.describe Ledger::ItemPolicy, type: :policy do
  item = lambda do |ledger, linked_object: nil|
    Ledger::Item.new(linked_object:).tap { it.association(:primary_ledger).target = ledger }
  end

  authz_equivalence(org: { "private" => -> { authz_org }, "transparent" => -> { authz_org(transparent: true) } }) do |event, user|
    records = {
      "on the org's ledger"         => item.call(event.ledger),
      "on a card grant's ledger"    => item.call(Ledger.new(primary: true, card_grant: CardGrant.new(event:))),
      "on no ledger"                => item.call(nil),
      # cardholder? must only match card charges: nothing else has a cardholder.
      "an ACH transfer's item"      => item.call(event.ledger, linked_object: AchTransfer.new(event:)),
      # No cardholder and no user are both nil, so a signed-out visitor
      # compares equal to the cardholder unless cardholder? asks for a user.
      "a charge with no cardholder" => item.call(event.ledger, linked_object: CardCharge.new),
    }
    if user
      charge = CardCharge.new(stripe_card: StripeCard.new(stripe_cardholder: StripeCardholder.new(user:)))
      records["the persona's card charge"] = item.call(event.ledger, linked_object: charge)
      # Being the cardholder doesn't open an item that's on no ledger.
      records["the persona's card charge on no ledger"] = item.call(nil, linked_object: charge)
    end
    records
  end

  # The harness asks rules without arguments; callers also pass a tag.
  it "answers toggle_tag? with a tag like Pundit" do
    event = authz_org
    on_card_grant = Ledger.new(primary: true, card_grant: CardGrant.new(event:))
    tags = [create(:tag, event:), create(:tag)]

    %i[member reader admin].each do |persona|
      user = authz_user(persona, event)
      [item.call(event.ledger), item.call(on_card_grant)].product(tags).each do |record, tag|
        expect(described_class.new(user, record).toggle_tag?(tag))
          .to eq(PunditLegacy::Ledger::ItemPolicy.new(user, record).toggle_tag?(tag)), "#{persona}, #{tag.event == event ? "own" : "other"} tag"
      end
    end
  end
end
