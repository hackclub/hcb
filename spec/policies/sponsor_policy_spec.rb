# frozen_string_literal: true

require "rails_helper"

RSpec.describe SponsorPolicy, type: :policy do
  # Deleting a sponsor voids its open invoices, so it takes the same role as
  # InvoicePolicy#void?.
  describe "destroy?" do
    before { allow_any_instance_of(Sponsor).to receive(:create_stripe_customer).and_return(true) }

    rule_matrix :destroy?, record: ->(event) { create(:sponsor, event:) }, web: %i[manager parent_manager admin], v4: %i[manager parent_manager]
  end

  describe "#permitted_attributes" do
    # Only staff may move a contact to another org (event_id). In v4 that
    # needs admin:write, and "pretend not to be admin" is ignored.
    surfaces = {
      web: nil,
      v4: "read write",
      v4_admin: "read write admin:read admin:write",
      v4_admin_read: "read write admin:read",
      v4_admin_write: "read write admin:write",
    }
    staff_on = {
      admin: %i[web v4_admin v4_admin_write],
      admin_pretending: %i[v4_admin v4_admin_write],
    }

    AuthorizationMatrix::PERSONAS.each do |persona|
      it "permits event_id for #{persona.to_s.tr("_", " ")} only where they act as staff", :aggregate_failures do
        user = authz_user(persona, authz_org)

        surfaces.each do |surface, scopes|
          api = authz_v4_api(user, scopes:) if scopes
          attrs = described_class.new(Sponsor, user:, api:).permitted_attributes

          expect(attrs.include?(:event_id)).to eq(staff_on.fetch(persona, []).include?(surface)), "#{persona} on #{surface}: #{attrs.inspect}"
        end
      end
    end
  end
end
