# frozen_string_literal: true

require "rails_helper"

RSpec.describe Payroll::InvoicePolicy, type: :policy do
  contractors = ->(event) { event.tap { Flipper.enable(:payments_contractors_refresh_2026_06_26, it) } }

  authz_equivalence(org: {
                      "private"     => -> { contractors.call(authz_org) },
                      "transparent" => -> { contractors.call(authz_org(transparent: true)) },
                      "demo"        => -> { contractors.call(authz_org(:demo_mode)) },
                      # Approving pays the contractor, which a frozen org can't do.
                      "frozen"      => -> { contractors.call(authz_org(financially_frozen: true)) },
                    }) do |event, user|
    invoice = lambda do |state, email: create(:user).email, legal_entity: nil|
      position = Payroll::Position.new(payee: Payee.new(event:, email:, legal_entity:), aasm_state: state).tap do
        it.association(:event).target = event
        it.association(:legal_entity).target = legal_entity
      end
      Payroll::Invoice.new(payroll_position: position)
    end
    records = {
      "to someone else, onboarding" => invoice.call("onboarding"),
      "to someone else, onboarded"  => invoice.call("onboarded"),
    }
    if user
      legal_entity = create(:legal_entity_user, user:).legal_entity
      records["from the persona, onboarding"] = invoice.call("onboarding", legal_entity:)
      records["from the persona, onboarded"] = invoice.call("onboarded", legal_entity:)
      records["to the persona's email, onboarded"] = invoice.call("onboarded", email: user.email.upcase)
    end
    records
  end
end
