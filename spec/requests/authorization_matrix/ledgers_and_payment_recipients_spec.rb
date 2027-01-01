# frozen_string_literal: true

require "rails_helper"

# Who gets through the ledger and payment recipient pages.
RSpec.describe "Authorization matrix: ledgers and payment recipients", type: :request do
  org_members = %i[reader member manager parent_reader parent_member parent_manager auditor admin]

  describe "GET /ledgers/:id" do
    role_matrix(interface: :web, allowed: org_members, org: -> { authz_org(:with_positive_balance) },
                authorizes: ->(event) { [:view_details?, event.ledger] }) do |_user, event|
      get ledger_path(event.ledger)
    end
  end

  describe "GET /ledgers/:id for a card grant" do
    role_matrix(interface: :web, allowed: org_members, org: -> { authz_org(:with_positive_balance) },
                authorizes: ->(_event) { [:view_details?, @ledger] }) do |_user, event|
      get ledger_path(@ledger = create(:card_grant, event:).ledger)
    end
  end

  describe "GET /ledgers/:id for a legal entity" do
    role_matrix(interface: :web, allowed: %i[auditor admin], authorizes: ->(_event) { [:view_details?, @ledger] }) do |_user, _event|
      get ledger_path(@ledger = create(:legal_entity).ledger)
    end
  end

  describe "DELETE /:event_id/payment_recipients/:id" do
    # Deleting goes back to the new ACH transfer form.
    role_matrix(interface: :web, allowed: %i[member manager parent_manager admin], allowed_redirect: /\/ach_transfers\/new\z/,
                authorizes: ->(_event) { [:destroy?, @recipient] }) do |_user, event|
      delete event_payment_recipient_path(event, @recipient = create(:payment_recipient, event:))
    end

    it "deletes the recipient for a member" do
      event = authz_org
      recipient = create(:payment_recipient, event:)
      authz_sign_in(authz_user(:member, event))

      expect { delete event_payment_recipient_path(event, recipient) }.to change(PaymentRecipient.unscoped, :count).by(-1)
    end

    it "keeps the recipient for a reader" do
      event = authz_org
      recipient = create(:payment_recipient, event:)
      authz_sign_in(authz_user(:reader, event))

      expect { delete event_payment_recipient_path(event, recipient) }.not_to change(PaymentRecipient.unscoped, :count)
    end

    # The org is gone, so nobody can delete its recipients:
    # Role checks answer false for everyone, admins included, without an org.
    it "keeps a deleted org's recipient, even for an admin" do
      event = authz_org
      recipient = create(:payment_recipient, event:)
      event.destroy!
      authz_sign_in(create(:user, :make_admin))

      # The deleted org can no longer be found, so the path names its parent
      # instead. The controller only looks up the recipient.
      expect { delete event_payment_recipient_path(event.parent, recipient), headers: { "Referer" => root_url } }.not_to change(PaymentRecipient.unscoped, :count)
      expect(flash[:error]).to eq(AuthorizationMatrix::NOT_AUTHORIZED_FLASH)
    end
  end
end
