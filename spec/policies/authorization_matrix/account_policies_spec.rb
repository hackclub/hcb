# frozen_string_literal: true

require "rails_helper"

# Accounts, legal entities, their tax forms and payout methods belong to
# people, not to orgs, so org roles give nothing here: a rule passes for the
# owner, for staff, or for nobody. Each example asks one persona every rule of
# the policy about one record, and expects exactly the rules listed for them.
#
# Staff powers are the only thing that depends on the surface: in v4 they need
# the token's admin scope, and "pretend not to be admin" is ignored.
module AccountPolicyMatrix
  SIGNED_IN = AuthorizationMatrix::PERSONAS - %i[signed_out]
  AUDITORS = %i[auditor admin].freeze
  ADMINS = %i[admin].freeze
  # Asked with an admin token: staff, and an outsider who must get nothing from it.
  WITH_ADMIN_TOKEN = %i[outsider auditor admin admin_pretending].freeze
  V4_AUDITORS = %i[auditor admin admin_pretending].freeze
  V4_ADMINS = %i[admin admin_pretending].freeze
  V4_ADMIN = "read write admin:read admin:write"

  # table:  { [rules] => personas who pass them }. Rules not listed pass for nobody.
  # rules:  rules the policy must answer, so one that goes missing fails rather
  #         than dropping out. Everything else the policy answers is asked too.
  # except: rules callers never ask about this kind of record.
  def allowed_rules(name, record:, table:, surface: :web, personas: AuthorizationMatrix::PERSONAS, rules: [], except: [], v4_scopes: "read write", v4_resource: nil)
    authz_check_personas!(personas + table.values.flatten)
    listed = table.keys.flatten
    raise ArgumentError, "table lists rules in except: #{(listed & except).inspect}" if listed.intersect?(except)

    # The org and a user per persona are shared by the file, as in rule_matrix,
    # and found again in each example. Each example builds its own record.
    shared_org = authz_shared_org(personas, nil)

    personas.each do |persona|
      it "#{name}, #{surface}: #{persona.to_s.tr("_", " ")}" do
        event = public_send(shared_org)
        user = authz_shared_user(shared_org, persona)
        built = instance_exec(event, user, &record)
        asked = (account_policy_rules | rules | listed) - except
        expected = table.select { |_rules, who| who.include?(persona) }.keys.flatten

        allowed = asked.select { authz_rule_result(it, built, user, surface:, v4_scopes:, v4_resource:) }
        expect(allowed.sort).to eq(expected.sort)
      end
    end
  end

  module Helpers
    # Every rule the policy under test answers.
    def account_policy_rules = AuthorizationMatrix.rules(described_class)

    # The rules a signed-out visitor passes about `record`.
    def rules_passing_signed_out(rules, record)
      rules.select { authz_rule_result(it, record, nil, surface: :web, v4_scopes: nil) }
    end
  end
end

RSpec.configure do |config|
  config.extend AccountPolicyMatrix, account_matrix: true
  config.include AccountPolicyMatrix::Helpers, account_matrix: true
end

RSpec.describe UserPolicy, :account_matrix, type: :policy do
  m = AccountPolicyMatrix
  pages = %i[show? edit? edit_address? edit_payout? edit_tax? edit_featurepreviews? edit_security? edit_notifications? edit_integrations?]
  admin_page = %i[edit_admin? toggle_pretend_is_not_admin?]
  details = %i[audit_log? admin_details? admin_details_ach_transfers? admin_details_check_deposits? admin_details_disbursements?
               admin_details_emails? admin_details_emburse_cards? admin_details_increase_checks? admin_details_invoices?
               admin_details_lob_checks? admin_details_missing_receipts? admin_details_payments?
               admin_details_reimbursement_reports? admin_details_stripe_cards? admin_details_stripe_transactions?]
  changes = %i[update? generate_totp? enable_totp? disable_totp? disable_backup_codes? delete_profile_picture?
               reset_billing_address? start_sms_auth_verification? complete_sms_auth_verification? receipt_report?
               enable_feature? disable_feature? logout_session? logout_all?]
  owner_only = %i[generate_backup_codes? activate_backup_codes?]
  admin_only = %i[impersonate? suppress_card_locking? clear_card_locking_suppression? change_admin_settings? skip_phone_change_limit?]
  # Superadmins on a session that isn't impersonating them. No persona is a
  # superadmin, and these examples pass no session.
  superadmin_only = %i[change_access_level? lock_admin_accounts?]
  own_pretend = %i[change_pretend_is_not_admin?]
  # With no session, staff only. spec/helpers/role_helper_rules_spec.rb asks
  # it on an impersonated session too.
  impersonated_sessions = %i[view_impersonated_sessions?]
  # A person's own information shown to staff: the admin menu on a mention,
  # and someone else's Wrapped (asked with User).
  own_information = %i[view_admin_menu? view_anyones_wrapped?]

  rules = pages + admin_page + details + changes + owner_only + admin_only + superadmin_only + own_pretend + impersonated_sessions + own_information

  someone_else = ->(_event, _user) { create(:user) }
  themselves = ->(_event, user) { user }

  allowed_rules "someone else's account", record: someone_else, rules:,
                                          table: { pages + admin_page + details + impersonated_sessions + own_information => m::AUDITORS, changes + admin_only => m::ADMINS }
  allowed_rules "someone else's account", record: someone_else, rules:, surface: :v4, table: {}
  allowed_rules "someone else's account, admin:read token", record: someone_else, rules:, surface: :v4, personas: m::WITH_ADMIN_TOKEN,
                                                            v4_scopes: "read write admin:read", table: { pages + admin_page + details + impersonated_sessions + own_information => m::V4_AUDITORS }
  allowed_rules "someone else's account, admin:write token", record: someone_else, rules:, surface: :v4, personas: m::WITH_ADMIN_TOKEN,
                                                             v4_scopes: "read write admin:write", table: { changes + admin_only => m::V4_ADMINS }

  # An admin who is pretending not to be one still gets their own admin
  # settings, to switch it back off.
  own_admin_page = %i[auditor admin admin_pretending]
  own_on_the_web = { pages + changes + owner_only => m::SIGNED_IN, admin_page + own_pretend => own_admin_page, details + impersonated_sessions + own_information => m::AUDITORS, admin_only => m::ADMINS }
  allowed_rules "their own account", record: themselves, rules:, personas: m::SIGNED_IN, table: own_on_the_web
  allowed_rules "their own account", record: themselves, rules:, personas: m::SIGNED_IN, surface: :v4,
                                     table: { pages + changes + owner_only => m::SIGNED_IN }
  allowed_rules "their own account, admin:read token", record: themselves, rules:, personas: m::WITH_ADMIN_TOKEN, surface: :v4,
                                                       v4_scopes: "read write admin:read",
                                                       table: { pages + changes + owner_only => m::WITH_ADMIN_TOKEN, admin_page + own_pretend + details + impersonated_sessions + own_information => m::V4_AUDITORS }
  allowed_rules "their own account, admin:write token", record: themselves, rules:, personas: m::WITH_ADMIN_TOKEN, surface: :v4,
                                                        v4_scopes: "read write admin:write",
                                                        table: { pages + changes + owner_only => m::WITH_ADMIN_TOKEN, admin_only => m::V4_ADMINS }

  describe "a signed-out visitor with no account to ask about" do
    it "isn't taken for its owner" do
      expect(rules_passing_signed_out(rules, nil)).to be_empty
    end
  end
end

RSpec.describe User::EmailUpdatePolicy, :account_matrix, type: :policy do
  m = AccountPolicyMatrix
  rules = %i[verify? authorize_change?]
  someone_elses = ->(_event, _user) { User::EmailUpdate.new(user: create(:user)) }
  their_own = ->(_event, user) { User::EmailUpdate.new(user:) }

  allowed_rules "someone else's email change", record: someone_elses, rules:, table: { rules => m::ADMINS }
  allowed_rules "someone else's email change", record: someone_elses, rules:, surface: :v4, table: {}
  allowed_rules "someone else's email change, admin:read token", record: someone_elses, rules:, surface: :v4, personas: m::WITH_ADMIN_TOKEN,
                                                                 v4_scopes: "read write admin:read", table: {}
  allowed_rules "someone else's email change, admin:write token", record: someone_elses, rules:, surface: :v4, personas: m::WITH_ADMIN_TOKEN,
                                                                  v4_scopes: "read write admin:write", table: { rules => m::V4_ADMINS }

  %i[web v4].each do |surface|
    allowed_rules "their own email change", record: their_own, rules:, surface:, personas: m::SIGNED_IN, table: { rules => m::SIGNED_IN }
  end

  describe "a signed-out visitor and an email change with no account" do
    it "isn't taken for its owner" do
      expect(rules_passing_signed_out(rules, User::EmailUpdate.new)).to be_empty
    end
  end
end

RSpec.describe LegalEntityPolicy, :account_matrix, type: :policy do
  m = AccountPolicyMatrix
  rules = %i[show? replace? set_legal_entity? switch? show_masked_tin? link_as_tax_legal_entity? create? new?]
  # Asked with the LegalEntity class.
  class_rules = %i[manage_anyones_payout_methods? relink_managed_legal_entities?]
  someone_elses = ->(_event, _user) { create(:legal_entity_user).legal_entity }
  their_own = ->(_event, user) { create(:legal_entity_user, user:).legal_entity }

  # Nobody but the taxpayer sees their TIN, moves their pending payments,
  # links a managed entity to theirs or creates their entity, on any surface.
  allowed_rules "someone else's entity", record: someone_elses, rules:, except: class_rules,
                                         table: { %i[show?] => m::AUDITORS, %i[replace? set_legal_entity?] => m::ADMINS }
  allowed_rules "someone else's entity", record: someone_elses, rules:, except: class_rules, surface: :v4, table: {}
  allowed_rules "someone else's entity, admin token", record: someone_elses, rules:, except: class_rules, surface: :v4, personas: m::WITH_ADMIN_TOKEN,
                                                      v4_scopes: m::V4_ADMIN, table: { %i[show?] => m::V4_AUDITORS, %i[replace? set_legal_entity?] => m::V4_ADMINS }

  %i[web v4].each do |surface|
    allowed_rules "their own entity", record: their_own, rules:, except: class_rules, surface:, personas: m::SIGNED_IN, table: { rules => m::SIGNED_IN }
  end

  allowed_rules "any entity", record: ->(_event, _user) { LegalEntity }, rules: class_rules, except: rules, table: { class_rules => m::ADMINS }
  allowed_rules "any entity", record: ->(_event, _user) { LegalEntity }, rules: class_rules, except: rules, surface: :v4, table: {}
  allowed_rules "any entity, admin token", record: ->(_event, _user) { LegalEntity }, rules: class_rules, except: rules, surface: :v4,
                                           personas: m::WITH_ADMIN_TOKEN, v4_scopes: m::V4_ADMIN, table: { class_rules => m::V4_ADMINS }
end

RSpec.describe Tax::FormPolicy, :account_matrix, type: :policy do
  m = AccountPolicyMatrix
  taxpayer_only = %i[update_electronic_consent? create_legal_entity? switch_legal_entity? discard? download?]
  form_rules = %i[show? electronic_consent? completed?] + taxpayer_only
  # tax/forms#create asks create? about the legal entity; the rest are asked about a form.
  entity_rules = %i[create? new?]
  # The Tax1099 import asks this with the Tax::Form class.
  class_rules = %i[import_from_tax1099?]
  someone_elses = ->(_event, _user) { create(:legal_entity_user).legal_entity }
  their_own = ->(_event, user) { create(:legal_entity_user, user:).legal_entity }
  form_of = ->(entity) { ->(event, user) { Tax::Form.new(legal_entity: instance_exec(event, user, &entity)) } }

  # Nobody but the taxpayer downloads or changes a form, on any surface.
  allowed_rules "someone else's form", record: form_of.call(someone_elses), rules: form_rules, except: entity_rules + class_rules,
                                       table: { %i[show? electronic_consent?] => m::AUDITORS, %i[completed?] => m::ADMINS }
  allowed_rules "someone else's form", record: form_of.call(someone_elses), rules: form_rules, except: entity_rules + class_rules, surface: :v4, table: {}
  allowed_rules "someone else's form, admin token", record: form_of.call(someone_elses), rules: form_rules, except: entity_rules + class_rules,
                                                    surface: :v4, personas: m::WITH_ADMIN_TOKEN, v4_scopes: m::V4_ADMIN,
                                                    table: { %i[show? electronic_consent?] => m::V4_AUDITORS, %i[completed?] => m::V4_ADMINS }

  allowed_rules "starting a form for someone else's entity", record: someone_elses, rules: entity_rules, except: form_rules + class_rules,
                                                             table: { entity_rules => m::ADMINS }
  allowed_rules "starting a form for someone else's entity", record: someone_elses, rules: entity_rules, except: form_rules + class_rules, surface: :v4, table: {}

  %i[web v4].each do |surface|
    allowed_rules "their own form", record: form_of.call(their_own), rules: form_rules, except: entity_rules + class_rules,
                                    surface:, personas: m::SIGNED_IN, table: { form_rules => m::SIGNED_IN }
    allowed_rules "starting a form for their own entity", record: their_own, rules: entity_rules, except: form_rules + class_rules,
                                                          surface:, personas: m::SIGNED_IN, table: { entity_rules => m::SIGNED_IN }
  end

  allowed_rules "importing forms", record: ->(_event, _user) { Tax::Form }, rules: class_rules, except: form_rules + entity_rules, table: { class_rules => m::ADMINS }
  allowed_rules "importing forms", record: ->(_event, _user) { Tax::Form }, rules: class_rules, except: form_rules + entity_rules, surface: :v4, table: {}
  allowed_rules "importing forms, admin token", record: ->(_event, _user) { Tax::Form }, rules: class_rules, except: form_rules + entity_rules, surface: :v4,
                                                personas: m::WITH_ADMIN_TOKEN, v4_scopes: m::V4_ADMIN, table: { class_rules => m::V4_ADMINS }
end

RSpec.describe LegalEntity::PayoutMethodPolicy, :account_matrix, type: :policy do
  m = AccountPolicyMatrix
  rules = %i[create? new? update? edit? set_default? archive? complete_details?]
  method_on = ->(entity) { LegalEntity::PayoutMethod.new(legal_entity: entity) }
  someone_elses = ->(_event, _user) { method_on.call(create(:legal_entity_user).legal_entity) }
  their_own = ->(_event, user) { method_on.call(create(:legal_entity_user, user:).legal_entity) }
  managed = lambda do |event, user|
    method_on.call(create(:legal_entity, managing_event_id: event.id).tap { create(:payee, event:, legal_entity: it, email: user.email) })
  end

  allowed_rules "a payout method on someone else's entity", record: someone_elses, rules:, table: { rules => m::ADMINS }
  allowed_rules "a payout method on someone else's entity", record: someone_elses, rules:, surface: :v4, table: {}
  allowed_rules "a payout method on someone else's entity, admin token", record: someone_elses, rules:, surface: :v4, personas: m::WITH_ADMIN_TOKEN,
                                                                         v4_scopes: m::V4_ADMIN, table: { rules => m::V4_ADMINS }

  %i[web v4].each do |surface|
    allowed_rules "a payout method on their own entity", record: their_own, rules:, surface:, personas: m::SIGNED_IN, table: { rules => m::SIGNED_IN }
  end

  # Only an entity's users manage where it's paid.
  allowed_rules "a payout method on an entity an org manages", record: managed, rules:, personas: m::SIGNED_IN, table: { rules => m::ADMINS }
  allowed_rules "a payout method on an entity an org manages", record: managed, rules:, personas: m::SIGNED_IN, surface: :v4, table: {}
end
