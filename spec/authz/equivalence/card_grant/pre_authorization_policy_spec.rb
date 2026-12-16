# frozen_string_literal: true

require "rails_helper"

RSpec.describe CardGrant::PreAuthorizationPolicy, type: :policy do
  authz_equivalence do |event, user|
    pre_authorization = lambda do |cardholder|
      CardGrant::PreAuthorization.new(card_grant: CardGrant.new(event:, user: cardholder)).tap do
        it.association(:event).target = event
        it.association(:user).target = cardholder
      end
    end
    records = {
      "for someone else"              => pre_authorization.call(create(:user)),
      "for someone else, org deleted" => pre_authorization.call(create(:user)).tap { it.association(:event).target = nil },
    }
    records["for the persona"] = pre_authorization.call(user) if user
    records
  end
end
