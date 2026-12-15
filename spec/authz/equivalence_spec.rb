# frozen_string_literal: true

require "rails_helper"

# Every converted policy answers like its Pundit version, for every persona
# and surface. See spec/support/authz_equivalence.rb.
AuthzEquivalence.records "LedgerPolicy", org: -> { authz_org(:with_positive_balance) } do |event|
  {
    "org ledger"                   => event.ledger,
    "card grant ledger"            => create(:card_grant, event:).ledger,
    "legal entity ledger (no org)" => create(:legal_entity).ledger,
  }
end

RSpec.describe "Authz policies answer like their Pundit versions", type: :policy do
  AuthzEquivalence.pairs.each do |legacy, current|
    describe current.name do
      it "answers every rule the Pundit version did" do
        missing = AuthzEquivalence.rules(legacy) - AuthzEquivalence.rules(current)
        expect(missing).to be_empty, "#{current.name} doesn't answer #{missing.join(", ")}"
      end

      it "has records where each of its rules allows someone and denies someone" do
        uncovered = authz_equivalence_uncovered(legacy)
        expect(uncovered).to be_empty, "add records that reach these rules (or list them in uncovered:): #{uncovered.map { |rule, seen| "#{rule} only #{seen.join(", ")}" }.join("; ")}"
      end

      AuthzEquivalence::SURFACES.each_key do |surface|
        AuthorizationMatrix::PERSONAS.each do |persona|
          it "#{surface}: #{persona.to_s.tr("_", " ")}" do
            differences = authz_equivalence_differences(legacy, current, persona:, surface:)
            expect(differences).to be_empty, AuthzEquivalence.report(differences)
          end
        end
      end
    end
  end
end
