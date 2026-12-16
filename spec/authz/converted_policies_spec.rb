# frozen_string_literal: true

require "rails_helper"

# Records and tokens the role matrices don't build: records with no org,
# tokens holding only one admin scope, soft-deleted orgs and positions, and
# list scopes of policies that never declared one.
RSpec.describe "Authz policies on unusual records and tokens", type: :policy do
  describe Authz::LedgerPolicy do
    let(:event) { authz_org(:with_positive_balance) }

    it "keeps only auditors and admins on a legal entity's ledger" do
      ledger = create(:legal_entity).ledger
      allowed = AuthorizationMatrix::PERSONAS.select { described_class.new(ledger, user: authz_user(it, event)).apply(:show?) }

      expect(allowed).to contain_exactly(:auditor, :admin)
    end

    it "doesn't let an admin:write token read a legal entity's ledger without admin:read" do
      admin = create(:user, :make_admin)
      ledger = create(:legal_entity).ledger
      api = Authz::ApiAccess.new(token: create(:api_token, user: admin, scopes: "read write admin:write"), resource: nil)

      expect(described_class.new(ledger, user: admin, api:).apply(:show?)).to be(false)
    end

    it "ignores a reader whose position was removed" do
      position = authz_accept(create(:organizer_position, event:, role: :reader))
      position.destroy!

      expect(described_class.new(event.ledger, user: position.user).apply(:show?)).to be(false)
    end

    it "doesn't let a member of a child org read the parent's ledger" do
      user = authz_position_user(event, :manager)

      expect(described_class.new(event.parent.ledger, user:).apply(:show?)).to be(false)
    end

    it "doesn't let the card grant's recipient read its ledger without a position" do
      grant = create(:card_grant, event:)

      expect(described_class.new(grant.ledger, user: grant.user).apply(:show?)).to be(false)
    end

    it "answers again, not from memory, when asked twice" do
      user = create(:user)
      policy = described_class.new(event.ledger, user:)
      expect(policy.apply(:show?)).to be(false)

      authz_accept(create(:organizer_position, event:, user:, role: :reader))

      expect(policy.apply(:show?)).to be(true)
    end
  end

  describe Authz::PaymentRecipientPolicy do
    let(:event) { authz_org }

    it "lets nobody delete a deleted org's recipient" do
      recipient = create(:payment_recipient, event:)
      users = AuthorizationMatrix::PERSONAS.index_with { authz_user(it, event) }
      event.destroy!
      recipient.reload

      allowed = users.select { |_persona, user| described_class.new(recipient, user:).apply(:destroy?) }.keys

      expect(allowed).to be_empty
    end

    it "ignores a member whose position was removed" do
      position = authz_accept(create(:organizer_position, event:, role: :member))
      recipient = create(:payment_recipient, event:)
      position.destroy!

      expect(described_class.new(recipient, user: position.user).apply(:destroy?)).to be(false)
    end

    it "doesn't let a child org's manager touch the parent's recipient" do
      user = authz_position_user(event, :manager)
      recipient = create(:payment_recipient, event: event.parent)

      expect(described_class.new(recipient, user:).apply(:show?)).to be(false)
      expect(described_class.new(recipient, user:).apply(:destroy?)).to be(false)
    end
  end

  # Neither policy has a list scope. Nothing asks for these lists; if
  # something starts to, it gets an error instead of every row.
  describe "list scopes" do
    [Ledger, PaymentRecipient].each do |model|
      it "refuses to scope #{model.name.pluralize}" do
        expect { Authz.for(create(:user, :make_admin)).authorized_scope(model.all) }.to raise_error(ActionPolicy::UnknownScopeType)
      end
    end
  end

  # Api::Models::CardCharge is the v3 API's read-only HcbCode subclass. The
  # STI lookup would answer it with HcbCodePolicy, which the receipt endpoints
  # never ask, as they don't accept it as a receiptable.
  describe "receipt endpoints" do
    it "don't take the v3 API's card charge as a receiptable" do
      expect(ReceiptsController::RECEIPTABLE_TYPE_MAP).not_to have_key("Api::Models::CardCharge")
      expect(ReceiptablesController::RECEIPTABLE_TYPE_MAP).not_to have_key("Api::Models::CardCharge")
    end
  end

  describe "Authz::SponsorPolicy#permitted_attributes" do
    it "lets only admins who aren't pretending move a sponsor to another org" do
      event = authz_org
      allowed = AuthorizationMatrix::PERSONAS.select do |persona|
        Authz::SponsorPolicy.new(Sponsor, user: authz_user(persona, event)).permitted_attributes.include?(:event_id)
      end

      expect(allowed).to eq(%i[admin])
    end
  end
end
