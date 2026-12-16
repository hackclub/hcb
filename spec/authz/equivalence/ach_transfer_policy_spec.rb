# frozen_string_literal: true

require "rails_helper"

RSpec.describe AchTransferPolicy, type: :policy do
  authz_equivalence(org: { "live" => -> { authz_org }, "demo" => -> { authz_org(:demo_mode) } }) do |event|
    { "on the org" => AchTransfer.new(event:) }
  end

  # Event is soft-deleted (acts_as_paranoid), so a transfer whose org was
  # deleted answers `event` with nil. Pundit denied everyone but admins, for
  # whom `nil.demo_mode?` raised; Authz denies everyone.
  describe "a transfer whose org is gone" do
    orphan = -> { AchTransfer.new(event: nil) }

    %i[signed_out outsider auditor admin].each do |persona|
      it "still answers the rules that don't need the org for #{persona.to_s.tr("_", " ")}" do
        user = authz_user(persona, authz_org)

        %i[index? show? new? view_account_routing_numbers? approve? reject? toggle_speed? reverse?].each do |rule|
          pundit = AuthzEquivalence.outcome { PunditLegacy::AchTransferPolicy.new(user, orphan.call).public_send(rule) }
          authz = AuthzEquivalence.outcome { described_class.new(user, orphan.call).public_send(rule) }

          expect(AuthzEquivalence.raised?(pundit)).to be(false), "#{rule} #{pundit} with Pundit"
          expect(authz).to eq(pundit), rule.to_s
        end
      end

      it "denies create?, cancel? and transfer_confirmation_letter? for #{persona.to_s.tr("_", " ")}" do
        user = authz_user(persona, authz_org)

        %i[create? cancel? transfer_confirmation_letter?].each do |rule|
          pundit = AuthzEquivalence.outcome { PunditLegacy::AchTransferPolicy.new(user, orphan.call).public_send(rule) }

          expect(pundit).to eq(persona == :admin ? "raises NoMethodError" : :deny), rule.to_s
          expect(AuthzEquivalence.outcome { described_class.new(user, orphan.call).public_send(rule) }).to eq(:deny), rule.to_s
        end
      end
    end
  end
end
