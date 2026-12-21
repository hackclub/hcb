# frozen_string_literal: true

require "rails_helper"

RSpec.describe AchTransferPolicy, type: :policy do
  describe "#view_account_routing_numbers?" do
    funded_org = -> { authz_org(:with_positive_balance) }
    # The rule only reads the transfer's org, so one transfer on the shared
    # funded org serves every row, found again in each example.
    let_it_be_on_org(:transfer, org: funded_org) { |event| create(:ach_transfer, event:) }

    # Staff powers in v4 need an admin scope on the token, so with a plain
    # token admins only see routing numbers on the web.
    rule_matrix :view_account_routing_numbers?,
                record: ->(_event) { transfer },
                org: funded_org,
                web: %i[manager parent_manager admin],
                v4: %i[manager parent_manager]

    context "with an admin:write token" do
      # v4 ignores "pretend not to be admin".
      rule_matrix :view_account_routing_numbers?,
                  record: ->(_event) { transfer },
                  org: funded_org,
                  personas: %i[auditor admin admin_pretending],
                  v4: %i[admin admin_pretending],
                  v4_scopes: "read admin:write"
    end
  end
end
