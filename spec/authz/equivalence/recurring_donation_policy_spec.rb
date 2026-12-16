# frozen_string_literal: true

require "rails_helper"

RSpec.describe RecurringDonationPolicy, type: :policy do
  authz_equivalence(org: {
                      "live"              => -> { authz_org },
                      "demo"              => -> { authz_org(:demo_mode) },
                      "donation page off" => -> { authz_org(donation_page_enabled: false) },
                    },
                    uncovered: { show?: "allows everyone", pay?: "allows everyone", finished?: "allows everyone" }) do |event|
    {
      "active"   => RecurringDonation.new(event:, stripe_status: "active"),
      "canceled" => RecurringDonation.new(event:, stripe_status: "canceled"),
    }
  end
end
