# frozen_string_literal: true

require "rails_helper"

RSpec.describe LedgerPolicy, type: :policy do
  describe "#show?" do
    let(:event) { create(:event) }
    let(:ledger) { event.ledger }
    let(:user) { create(:user) }

    subject { described_class.new(ledger, user: user).apply(:show?) }

    context "as a signed-in user with no organizer position" do
      it "is denied" do
        is_expected.to eq(false)
      end
    end

    context "as a reader" do
      before { create(:organizer_position, user:, event:, role: :reader) }

      it "is allowed" do
        is_expected.to eq(true)
      end
    end

    context "as an auditor" do
      let(:user) { create(:user, :make_auditor) }

      it "is allowed even without an organizer position" do
        is_expected.to eq(true)
      end
    end

    context "with a card grant's ledger, which has no event of its own" do
      # Stub transfer_money to avoid disbursement side effects (see ledger_spec.rb)
      before { allow_any_instance_of(CardGrant).to receive(:transfer_money) }

      let(:card_grant) { create(:card_grant) }
      let(:ledger) { card_grant.ledger }

      it "is denied for a signed-in user with no organizer position" do
        is_expected.to eq(false)
      end

      it "is allowed for a reader of the card grant's event" do
        create(:organizer_position, user:, event: card_grant.event, role: :reader)

        is_expected.to eq(true)
      end
    end
  end

  # Ledgers of every owner kind, on the web and with each kind of v4 token.
  # These pin today's answers, so a change here is deliberate.
  %i[show? view_details?].each do |rule|
    describe "#{rule} across ledgers and tokens" do
      on_the_org = %i[reader member manager parent_reader parent_member parent_manager]
      readers = %i[auditor admin admin_pretending]
      writers = %i[admin admin_pretending]
      # label => [build, has an org]
      ledgers = {
        "an org ledger"          => [->(event) { event.ledger }, true],
        "a card grant ledger"    => [->(event) { create(:card_grant, event:).ledger }, true],
        "a legal entity ledger"  => [->(_event) { create(:legal_entity).ledger }, false],
        "a ledger with no owner" => [->(_event) { create(:ledger) }, false],
        "a deleted org's ledger" => [->(event) { event.ledger.tap { event.destroy! }.reload }, false],
      }
      # label => [scopes, admin_scope_resource, admin read scope?, admin write scope?]
      tokens = {
        "admin:read only"                      => ["read write admin:read", nil, true, false],
        "admin:write only"                     => ["read write admin:write", nil, false, true],
        "admin:ledgers:read only"              => ["read write admin:ledgers:read", :ledgers, true, false],
        "admin:ledgers:write only"             => ["read write admin:ledgers:write", :ledgers, false, true],
        "another resource's admin scopes"      => ["read write admin:events:read admin:events:write", :ledgers, false, false],
        "admin:ledgers scopes, resource unset" => ["read write admin:ledgers:read admin:ledgers:write", nil, false, false],
      }

      # Stub transfer_money to avoid disbursement side effects (see ledger_spec.rb)
      before { allow_any_instance_of(CardGrant).to receive(:transfer_money) }

      ledgers.each do |label, (build, has_org)|
        members = has_org ? on_the_org : []

        describe label do
          rule_matrix rule, record: build, web: members + %i[auditor admin], v4: members

          tokens.each do |token, (scopes, resource, read, write)|
            describe "with an #{token} token" do
              staff = (read ? readers : []) | (write && has_org ? writers : [])
              rule_matrix rule, record: build, v4_scopes: scopes, v4_resource: resource, v4: members + staff
            end
          end
        end
      end
    end
  end
end
