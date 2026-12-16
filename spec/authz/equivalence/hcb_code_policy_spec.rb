# frozen_string_literal: true

require "rails_helper"

RSpec.describe HcbCodePolicy, type: :policy do
  authz_equivalence do |event, user|
    on_org = -> { create(:canonical_transaction).tap { create(:canonical_event_mapping, canonical_transaction: it, event:) }.local_hcb_code }
    charge = ->(cardholder) { on_org.call.tap { allow(it).to receive_messages(stripe_card?: true, stripe_cardholder: cardholder) } }

    records = {
      "on the org"                       => on_org.call,
      "on no org"                        => create(:canonical_transaction).local_hcb_code,
      "a card charge by someone else"    => charge.call(create(:stripe_cardholder)),
      "a card charge with no cardholder" => charge.call(nil),
    }
    if user
      cardholder = create(:stripe_cardholder, user:)
      records["a card charge by the persona"] = charge.call(cardholder)
      # Off the persona's orgs, so only being the cardholder can let them in, and
      # not a card charge, so that alone doesn't make them the purchaser.
      off_org = -> { create(:canonical_transaction).tap { create(:canonical_event_mapping, canonical_transaction: it, event: create(:event)) }.local_hcb_code }
      records["another org's card charge by the persona"] = off_org.call.tap { allow(it).to receive_messages(stripe_card?: true, stripe_cardholder: cardholder) }
      records["another org's transaction, not a card charge, with the persona as cardholder"] = off_org.call.tap { allow(it).to receive_messages(stripe_card?: false, stripe_cardholder: cardholder) }
    end
    records
  end
end
