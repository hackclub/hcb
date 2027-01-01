# frozen_string_literal: true

require "rails_helper"

# AgentDb::Access answers for every organization at once what
# Authz::Membership answers for one. They must never disagree.
RSpec.describe AgentDb::Access, :agent_db do
  agent_tables SpecOrganizationsTable

  let!(:org) { authz_org }
  let!(:child) { create(:event, parent: org) }
  let!(:unrelated) { authz_org }

  (AuthorizationMatrix::PERSONAS - %i[signed_out]).each do |persona|
    it "matches Authz::Membership for #{persona}" do
      user = authz_user(persona, org)
      levels = described_class.levels_for(user)

      Event.find_each do |event|
        AgentDb::ORG_ROLES.each do |role, level|
          expect(levels.fetch(event.id, 0) >= level).to eq(Authz::Membership.role_at_least?(user, event, role)), "#{role} on event #{event.id}"
        end
      end
    end
  end
end
