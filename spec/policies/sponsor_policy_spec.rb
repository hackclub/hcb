# frozen_string_literal: true

require "rails_helper"

# permitted_attributes lives on the Pundit facade, copied by hand: the
# equivalence spec checks it exists, not what it answers.
RSpec.describe SponsorPolicy, type: :policy do
  describe "#permitted_attributes" do
    # Only staff may move a contact to another org (event_id). In v4 that
    # needs admin:write, and "pretend not to be admin" is ignored.
    staff_on = {
      admin: %i[web v4_admin v4_admin_write],
      admin_pretending: %i[v4_admin v4_admin_write],
    }

    AuthorizationMatrix::PERSONAS.each do |persona|
      it "permits event_id for #{persona.to_s.tr("_", " ")} only where they act as staff", :aggregate_failures do
        user = authz_user(persona, authz_org)

        AuthzEquivalence::SURFACES.each do |surface, scopes|
          context = scopes ? authz_v4_context(user, scopes:) : user
          attrs = described_class.new(context, Sponsor).permitted_attributes

          expect(attrs.include?(:event_id)).to eq(staff_on.fetch(persona, []).include?(surface)), "#{persona} on #{surface}: #{attrs.inspect}"
          # Goes when PunditLegacy::SponsorPolicy does.
          expect(attrs).to eq(PunditLegacy::SponsorPolicy.new(context, Sponsor).permitted_attributes)
        end
      end
    end
  end
end
