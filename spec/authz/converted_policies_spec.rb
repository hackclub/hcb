# frozen_string_literal: true

require "rails_helper"

# Cases the generated equivalence spec doesn't build: records with no org,
# tokens holding only one admin scope, soft-deleted orgs and positions, and
# list scopes of policies that never declared one.
RSpec.describe "Converted policies on records and tokens the equivalence spec skips", type: :policy do
  def differences(legacy, current, context, record)
    AuthzEquivalence.rules(legacy).filter_map do |rule|
      pundit = AuthzEquivalence.outcome { legacy.new(context, record).public_send(rule) }
      authz = AuthzEquivalence.outcome { current.new(context, record).public_send(rule) }
      if pundit != authz
        "#{rule} was #{pundit} with Pundit, #{authz} with Authz"
      elsif AuthzEquivalence.raised?(pundit)
        # Both raising compares nothing, so it counts as a difference too.
        "#{rule} #{pundit} on both sides, so nothing was compared"
      end
    end
  end

  v4_tokens = {
    "admin:read only"        => ["read write admin:read", nil],
    "admin:write only"       => ["read write admin:write", nil],
    "admin:ledgers:read"     => ["read write admin:ledgers:read", "ledgers"],
    "admin:ledgers:write"    => ["read write admin:ledgers:write", "ledgers"],
    "another resource's"     => ["read write admin:events:read admin:events:write", "ledgers"],
    "resource scope unasked" => ["read write admin:ledgers:read admin:ledgers:write", nil],
  }.freeze

  describe LedgerPolicy do
    let(:legacy) { PunditLegacy::LedgerPolicy }
    let(:event) { authz_org(:with_positive_balance) }

    ledgers = {
      "an org ledger"          => ->(event) { event.ledger },
      "a card grant ledger"    => ->(event) { create(:card_grant, event:).ledger },
      "a legal entity ledger"  => ->(_event) { create(:legal_entity).ledger },
      "a ledger with no owner" => ->(_event) { create(:ledger) },
      "a deleted org's ledger" => ->(event) { event.ledger.tap { event.destroy! }.reload },
    }

    ledgers.each do |label, build|
      describe label do
        AuthorizationMatrix::PERSONAS.each do |persona|
          it "#{persona.to_s.tr("_", " ")} gets the Pundit answer on the web and with each token" do
            user = authz_user(persona, event)
            ledger = instance_exec(event, &build)
            contexts = { "web" => user }.merge(v4_tokens.to_h { |token, (scopes, resource)| ["v4 #{token}", authz_v4_context(user, scopes:, resource:)] })

            found = contexts.flat_map { |surface, context| differences(legacy, described_class, context, ledger).map { "#{surface}: #{it}" } }
            expect(found).to be_empty
          end
        end
      end
    end

    it "keeps only auditors and admins on a legal entity's ledger" do
      ledger = create(:legal_entity).ledger
      allowed = AuthorizationMatrix::PERSONAS.select { described_class.new(authz_user(it, event), ledger).show? }

      expect(allowed).to contain_exactly(:auditor, :admin)
    end

    it "doesn't let an admin:write token read a legal entity's ledger without admin:read" do
      admin = create(:user, :make_admin)
      ledger = create(:legal_entity).ledger
      context = authz_v4_context(admin, scopes: "read write admin:write")

      expect(legacy.new(context, ledger).show?).to be(false)
      expect(described_class.new(context, ledger).show?).to be(false)
    end

    it "ignores a reader whose position was removed" do
      position = authz_accept(create(:organizer_position, event:, role: :reader))
      position.destroy!

      expect(described_class.new(position.user, event.ledger).show?).to be(false)
      expect(legacy.new(position.user, event.ledger).show?).to be(false)
    end

    it "doesn't let a member of a child org read the parent's ledger" do
      user = authz_position_user(event, :manager)

      expect(described_class.new(user, event.parent.ledger).show?).to be(false)
      expect(legacy.new(user, event.parent.ledger).show?).to be(false)
    end

    it "doesn't let the card grant's recipient read its ledger without a position" do
      grant = create(:card_grant, event:)

      expect(described_class.new(grant.user, grant.ledger).show?).to be(false)
      expect(legacy.new(grant.user, grant.ledger).show?).to be(false)
    end

    it "answers again, not from memory, when asked twice" do
      user = create(:user)
      policy = described_class.new(user, event.ledger)
      expect(policy.show?).to be(false)

      authz_accept(create(:organizer_position, event:, user:, role: :reader))

      expect(legacy.new(user, event.ledger).show?).to be(true)
      expect(policy.show?).to be(true)
    end
  end

  describe PaymentRecipientPolicy do
    let(:legacy) { PunditLegacy::PaymentRecipientPolicy }
    let(:event) { authz_org }

    recipients = {
      "a recipient"               => ->(event) { create(:payment_recipient, event:) },
      "a deleted org's recipient" => ->(event) { create(:payment_recipient, event:).tap { event.destroy! }.reload },
      "a recipient not saved yet" => ->(_event) { PaymentRecipient.new },
    }

    recipients.each do |label, build|
      describe label do
        AuthorizationMatrix::PERSONAS.each do |persona|
          it "#{persona.to_s.tr("_", " ")} gets the Pundit answer on the web and with each token" do
            user = authz_user(persona, event)
            recipient = instance_exec(event, &build)
            contexts = { "web" => user }.merge(v4_tokens.to_h { |token, (scopes, resource)| ["v4 #{token}", authz_v4_context(user, scopes:, resource:)] })

            found = contexts.flat_map { |surface, context| differences(legacy, described_class, context, recipient).map { "#{surface}: #{it}" } }
            expect(found).to be_empty
          end
        end
      end
    end

    it "lets nobody delete a deleted org's recipient, as before" do
      recipient = create(:payment_recipient, event:)
      users = AuthorizationMatrix::PERSONAS.index_with { authz_user(it, event) }
      event.destroy!
      recipient.reload

      allowed = users.select { |_persona, user| described_class.new(user, recipient).destroy? }.keys

      expect(allowed).to be_empty
    end

    it "ignores a member whose position was removed" do
      position = authz_accept(create(:organizer_position, event:, role: :member))
      recipient = create(:payment_recipient, event:)
      position.destroy!

      expect(described_class.new(position.user, recipient).destroy?).to be(false)
    end

    it "doesn't let a child org's manager touch the parent's recipient" do
      user = authz_position_user(event, :manager)
      recipient = create(:payment_recipient, event: event.parent)

      expect(described_class.new(user, recipient).show?).to be(false)
      expect(described_class.new(user, recipient).destroy?).to be(false)
    end
  end

  # Neither Pundit class declared a Scope, so Pundit's policy_scope returned
  # the list untouched. Nothing asks for these lists; if something starts to,
  # the facade refuses instead of handing every row out.
  describe "list scopes" do
    [LedgerPolicy, PaymentRecipientPolicy].each do |policy|
      it "#{policy.name}::Scope refuses, as the Authz policy has no list scope" do
        relation = policy.name.delete_suffix("Policy").constantize.all

        expect { policy::Scope.new(create(:user, :make_admin), relation).resolve }.to raise_error(ActionPolicy::UnknownScopeType)
      end
    end
  end
end
