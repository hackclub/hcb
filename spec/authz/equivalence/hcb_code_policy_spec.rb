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
    records["a card charge by the persona"] = charge.call(create(:stripe_cardholder, user:)) if user
    records
  end
end
