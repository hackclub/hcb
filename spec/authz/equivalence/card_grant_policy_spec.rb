# frozen_string_literal: true

require "rails_helper"

RSpec.describe CardGrantPolicy, type: :policy do
  authz_equivalence(org: {
                      # Standard and FeeWaived plans don't have card grants.
                      "transparent, card grants plan"  => lambda {
                        authz_org(transparent: true, plan_type: Event::Plan::HackClubAffiliate).tap { create(:card_grant_setting, event: it) }
                      },
                      "standard plan, conversions off" => lambda {
                        authz_org(plan_type: Event::Plan::Standard).tap { create(:card_grant_setting, event: it, reimbursement_conversions_enabled: false) }
                      },
                    }) do |event, user|
    manager = authz_position_user(event, :manager)
    other = create(:user)
    grant = ->(**attrs) { CardGrant.new(event:, sent_by: manager, user: other, **attrs) }
    records = {
      "active"                     => grant.call,
      "canceled"                   => grant.call(status: :canceled),
      "sent by an outsider"        => grant.call(sent_by: other),
      "on the new page"            => CardGrant.new(event:),
      "pre-authorization required" => grant.call(pre_authorization_required: true),
    }
    if user
      records["to the persona"] = grant.call(user:)
      records["to the persona, canceled"] = grant.call(user:, status: :canceled)
      records["to the persona, pre-authorization draft"] = grant.call(user:, pre_authorization: CardGrant::PreAuthorization.new)
      records["to the persona, pre-authorization approved"] = grant.call(user:, pre_authorization: CardGrant::PreAuthorization.new(aasm_state: "approved"))
    end
    records
  end
end
