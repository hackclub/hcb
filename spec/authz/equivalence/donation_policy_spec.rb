# frozen_string_literal: true

require "rails_helper"

RSpec.describe DonationPolicy, type: :policy do
  authz_equivalence(org: {
                      "live"              => -> { authz_org },
                      "demo"              => -> { authz_org(:demo_mode) },
                      "donation page off" => -> { authz_org(donation_page_enabled: false) },
                    }) { |event| { "a donation" => Donation.new(event:) } }
end
