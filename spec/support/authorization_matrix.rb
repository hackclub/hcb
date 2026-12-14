# frozen_string_literal: true

require "action_policy/testing"

# Helpers for "who can do what" specs.
#
# 1. rule_matrix (policy specs) says who passes a policy rule, on the web and
#    in v4, side by side. Web and v4 can only differ where this table says so.
#
#      RSpec.describe AchTransferPolicy, type: :policy do
#        rule_matrix :view_account_routing_numbers?,
#                    record: ->(event) { create(:ach_transfer, event:) },
#                    org: -> { authz_org(:with_positive_balance) },
#                    web: %i[manager parent_manager admin],
#                    v4: %i[manager parent_manager]
#      end
#
# 2. role_matrix (request specs) checks who can open a page or endpoint.
#
#      role_matrix(interface: :web, allowed: %i[reader member manager]) do |_user, event|
#        get event_path(event)
#      end
#
# Sensitive fields need no spec of their own: declare them in
# spec/support/sensitive_fields.rb, and any spec that renders one without its
# rule saying yes fails.
#
# Personas: signed_out; outsider (manages a different org); reader, member and
# manager of the org; parent_reader, parent_member and parent_manager (the same
# roles on its parent org); auditor; admin; admin_pretending (an admin with
# "pretend not to be admin" on). The default org is private and has a parent.
# Pass `org:` to build something else.
#
# Record today's behaviour, including known bugs. Mark a known-wrong row with
# `pending: { reader: "TICKET-123: readers shouldn't get this" }` so it stays
# visible; the fix flips it and RSpec reports the pending example as fixed.
module AuthorizationMatrix
  PERSONAS = %i[
    signed_out outsider
    reader member manager
    parent_reader parent_member parent_manager
    auditor admin admin_pretending
  ].freeze

  NOT_AUTHORIZED_FLASH = "You are not authorized to perform this action."

  module Helpers
    # A private org with a parent org. Traits and attributes apply to the
    # child: `authz_org(:with_positive_balance)`.
    def authz_org(*traits, transparent: false, **attributes)
      parent = create(:event, is_public: transparent)
      create(:event, *traits, parent:, is_public: transparent, **attributes)
    end

    # The user for a persona on `event`. Returns nil for :signed_out.
    def authz_user(persona, event)
      case persona
      when :signed_out then nil
      when :outsider then authz_position_user(create(:event), :manager)
      when :reader, :member, :manager then authz_position_user(event, persona)
      when :parent_reader, :parent_member, :parent_manager
        raise ArgumentError, "#{persona} needs an org with a parent" if event.parent.nil?

        authz_position_user(event.parent, persona.to_s.delete_prefix("parent_").to_sym)
      when :auditor then create(:user, :make_auditor)
      when :admin then create(:user, :make_admin)
      when :admin_pretending then create(:user, :make_admin, pretend_is_not_admin: true)
      else raise ArgumentError, "unknown persona #{persona.inspect}"
      end
    end

    # Another org that `user` manages (none for nil), for rules that span two orgs.
    def authz_managed_org(user, **attributes)
      create(:event, **attributes).tap { |event| authz_accept(create(:organizer_position, event:, user:, role: :manager)) if user }
    end

    # A member who has accepted their invite, as real members have.
    def authz_position_user(event, role)
      authz_accept(create(:organizer_position, event:, role:)).user
    end

    def authz_accept(position)
      position.tap { it.organizer_position_invite&.update!(accepted_at: Time.current) }
    end

    # Signs `user` in for web request specs. Does nothing for nil (signed out).
    def authz_sign_in(user)
      return if user.nil?

      session = create(:user_session, user:, expiration_at: 1.hour.from_now)
      allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(session)
    end

    # Authorization headers for a v4 token. Empty for nil (no token).
    # For a restricted app token: `scopes: "restricted card_grants:read"`.
    def authz_v4_headers(user, scopes: "read write")
      return {} if user.nil?

      { "Authorization" => "Bearer #{create(:api_token, user:, scopes:).token}" }
    end

    # What v4 controllers hand to policies (see Api::V4::ApplicationController#pundit_user).
    def authz_v4_context(user, scopes: "read write")
      user && ApiAdminContext.new(user, create(:api_token, user:, scopes:))
    end

    # Asks `rule` of the policy under test, as `user` on `surface`. Pundit
    # policies get a user or ApiAdminContext; Authz policies get user: and api:.
    def authz_rule_result(rule, record, user, surface:, v4_scopes:)
      if described_class < ActionPolicy::Base
        api = Authz::ApiAccess.new(token: user && create(:api_token, user:, scopes: v4_scopes), resource: nil) if surface == :v4
        described_class.new(record, user:, api:).apply(rule)
      else
        context = surface == :v4 ? authz_v4_context(user, scopes: v4_scopes) : user
        described_class.new(context, record).public_send(rule)
      end
    end

    # The [rule, record] pairs either gem checked while the block ran.
    def authz_checks(&)
      pundit = AuthorizationMatrix::PunditTracker.tracking { ActionPolicy::Testing::AuthorizeTracker.tracking(&) }
      pundit + ActionPolicy::Testing::AuthorizeTracker.calls.map { [it.rule, it.policy.record] }
    end

    # What happened to the last request: :allowed, :denied or :not_found.
    # `denied_flash` is a controller's own refusal message, for controllers
    # that rescue the denial themselves (events#show says it can't find the org).
    def authz_outcome(interface, denied_flash: nil)
      raise "server error #{response.status}: #{response.body.first(500)}" if response.status >= 500

      case interface
      when :web
        return :not_found if response.not_found?
        return :denied if flash[:error] == NOT_AUTHORIZED_FLASH
        return :denied if denied_flash && flash[:error] == denied_flash
        return :denied if response.redirect? && URI(response.location).path == "/users/auth"

        :allowed
      when :v4, :v3
        return :denied if response.unauthorized? || response.forbidden?
        return :not_found if response.not_found?

        :allowed
      else
        raise ArgumentError, "unknown interface #{interface.inspect}"
      end
    end
  end

  module DSL
    # One example per surface and persona ("web: allows manager", "v4: denies
    # admin"), checking `described_class.new(context, record).public_send(rule)`.
    # The web context is the user; the v4 context is what v4 controllers pass,
    # a user wrapped with a token scoped `v4_scopes`.
    #
    # record:  ->(event) { ... } or ->(event, user) { ... } builds the record
    #          the rule is asked about
    # web:     personas who pass on the web (leave out to skip the web)
    # v4:      personas who pass in v4 (leave out to skip v4)
    # pending: { persona => "ticket: why this row is wrong today" }, on every surface
    def rule_matrix(rule, record:, web: nil, v4: nil, v4_scopes: "read write", pending: {}, personas: PERSONAS, org: nil)
      surfaces = { web:, v4: }.compact
      raise ArgumentError, "pass web:, v4: or both" if surfaces.empty?

      authz_check_personas!(surfaces.values.flatten + pending.keys + personas)

      surfaces.each do |surface, allowed|
        personas.each do |persona|
          passes = allowed.include?(persona)

          it "#{surface}: #{passes ? "allows" : "denies"} #{persona.to_s.tr("_", " ")}" do
            pending(pending[persona]) if pending.key?(persona)

            event = org ? instance_exec(&org) : authz_org
            user = authz_user(persona, event)
            built = record.arity == 2 ? instance_exec(event, user, &record) : instance_exec(event, &record)
            result = authz_rule_result(rule, built, user, surface:, v4_scopes:)

            expect(result).to (passes ? be_truthy : be_falsey), "expected #{rule} to #{passes ? "allow" : "deny"} #{persona} on #{surface}, got #{result.inspect}"
          end
        end
      end
    end

    # One example per persona: "allows reader", "denies outsider", "hides from
    # outsider". The block runs after the persona is signed in (web) and gets
    # the user (nil when signed out) and the org.
    #
    # interface:    :web, :v4 or :v3
    # allowed:      personas expected to get through
    # not_found:    personas expected to get a 404 instead of a denial
    # pending:      { persona => "ticket: why this row is wrong today" }
    # denied_flash: the controller's own refusal message, if it has one
    # authorizes:   ->(event) { [:rule?, record] }, run after the request: the
    #               request must have checked that rule on that record (with
    #               either gem), so a page that checks the wrong thing fails
    def role_matrix(interface:, allowed:, not_found: [], pending: {}, personas: PERSONAS, org: nil, denied_flash: nil, authorizes: nil, &request)
      authz_check_personas!(allowed + not_found + pending.keys + personas)

      personas.each do |persona|
        expected =
          if allowed.include?(persona) then :allowed
          elsif not_found.include?(persona) then :not_found
          else :denied
          end
        verb = { allowed: "allows", denied: "denies", not_found: "hides from" }.fetch(expected)

        it "#{verb} #{persona.to_s.tr("_", " ")}" do
          pending(pending[persona]) if pending.key?(persona)

          event = org ? instance_exec(&org) : authz_org
          user = authz_user(persona, event)
          authz_sign_in(user) if interface == :web
          checks = authz_checks { instance_exec(user, event, &request) }

          outcome = authz_outcome(interface, denied_flash:)
          expect(outcome).to eq(expected), "expected #{persona} to be #{expected}, got #{outcome} (HTTP #{response.status})"

          if authorizes && user && expected != :not_found
            rule, target = instance_exec(event, &authorizes)
            checked = checks.any? { |r, record| r == rule && (target.is_a?(Module) ? record.is_a?(target) : record == target) }
            name = ->(record) { record.is_a?(Module) ? record.name : "#{record.class}##{record.try(:id)}" }
            expect(checked).to be(true), "expected the request to check #{rule} on #{name.call(target)}, it checked #{checks.map { |r, record| "#{r} on #{name.call(record)}" }}"
          end
        end
      end
    end

    private

    def authz_check_personas!(personas)
      unknown = personas - PERSONAS
      raise ArgumentError, "unknown personas: #{unknown.inspect}" if unknown.any?
    end
  end
end

module AuthorizationMatrix
  # Records Pundit's `authorize` calls, like Action Policy's AuthorizeTracker.
  module PunditTracker
    def self.tracking
      Thread.current[:authz_pundit_calls] = []
      yield
      Thread.current[:authz_pundit_calls]
    ensure
      Thread.current[:authz_pundit_calls] = nil
    end

    def authorize(record, query:, policy_class:)
      Thread.current[:authz_pundit_calls]&.push([query.to_sym, record.is_a?(Array) ? record.last : record])
      super
    end
  end
end

Pundit::Context.prepend(AuthorizationMatrix::PunditTracker)

RSpec.configure do |config|
  %i[request policy].each do |type|
    config.include AuthorizationMatrix::Helpers, type: type
    config.extend AuthorizationMatrix::DSL, type: type
  end
end
