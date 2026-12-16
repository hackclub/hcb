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
# roles on its parent org); child_manager (manages a sub-organization of the
# org: roles reach down the tree, never up); former_manager (was removed from
# the org); auditor; admin; admin_pretending (an admin with "pretend not to be
# admin" on). The default org is private and has a parent. Pass `org:` to build
# something else.
#
# Record today's behaviour, including known bugs. Mark a known-wrong row with
# `pending: { reader: "TICKET-123: readers shouldn't get this" }` so it stays
# visible; the fix flips it and RSpec reports the pending example as fixed.
# In rule_matrix, `pending: { web: { reader: "..." } }` marks one surface only.
module AuthorizationMatrix
  PERSONAS = %i[
    signed_out outsider
    reader member manager
    parent_reader parent_member parent_manager
    child_manager former_manager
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
      when :child_manager then authz_position_user(create(:event, parent: event, is_public: event.is_public), :manager)
      when :former_manager then authz_accept(create(:organizer_position, event:, role: :manager)).tap(&:destroy!).user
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
    # `resource` is the controller's admin_scope_resource (:comments in CommentsController).
    def authz_v4_context(user, scopes: "read write", resource: nil)
      user && ApiAdminContext.new(user, create(:api_token, user:, scopes:), resource:)
    end

    # Asks `rule` of the policy under test, as `user` on `surface`. Pundit
    # policies get a user or ApiAdminContext; Authz policies get the same
    # context turned into user: and api:, as the Pundit facade does.
    def authz_rule_result(rule, record, user, surface:, v4_scopes: "read write", v4_resource: nil)
      context = surface == :v4 ? authz_v4_context(user, scopes: v4_scopes, resource: v4_resource) : user
      if described_class < ActionPolicy::Base
        context_from_pundit = Authz.context_from_pundit(context)
        context_from_pundit[:api] = Authz::ApiAccess.new(token: nil, resource: v4_resource) if surface == :v4 && user.nil?
        described_class.new(record, **context_from_pundit).apply(rule)
      else
        described_class.new(context, record).public_send(rule)
      end
    end

    # The [rule, record, policy] calls either gem checked while the block ran.
    # Only authorize / authorize! are tracked, not allowed_to? or policy(x).rule?.
    # Action Policy records the rule after resolving aliases, so the policy is
    # kept to resolve the expected rule the same way (Pundit's policy is nil).
    def authz_checks(&)
      pundit = AuthorizationMatrix::PunditTracker.tracking { ActionPolicy::Testing::AuthorizeTracker.tracking(&) }
      pundit.map { [*it, nil] } + ActionPolicy::Testing::AuthorizeTracker.calls.map { [it.rule, it.policy.record, it.policy] }
    end

    def authz_checked?(checks, rule, target)
      checks.any? do |checked_rule, record, policy|
        rule_matches = checked_rule == rule || authz_resolve_rule(policy, rule) == checked_rule
        rule_matches && (target.is_a?(Module) ? record.is_a?(target) : record == target)
      end
    end

    # nil when the policy doesn't have the rule (Authz::Base raises for it),
    # so that check simply isn't the one expected.
    def authz_resolve_rule(policy, rule)
      policy&.resolve_rule(rule)
    rescue ActionPolicy::UnknownRule
      nil
    end

    # What happened to the last request: :allowed, :denied or :not_found.
    # Each is recognised on its own; any other response raises, so a refusal
    # the helper doesn't know can't pass as "allowed".
    # `denied_flash` is a controller's own refusal message, for controllers
    # that rescue the denial themselves (events#show says it can't find the org).
    # `allowed_redirect` matches the path of a redirect that means "allowed".
    def authz_outcome(interface, denied_flash: nil, allowed_redirect: nil)
      raise "server error #{response.status}: #{response.body.first(500)}" if response.status >= 500

      case interface
      when :web
        location = URI(response.location).path if response.redirect?
        return :not_found if response.not_found?
        return :denied if flash[:error] == NOT_AUTHORIZED_FLASH
        return :denied if denied_flash && flash[:error] == denied_flash
        return :denied if location == "/users/auth"
        return :allowed if response.successful?
        return :allowed if allowed_redirect && location&.match?(allowed_redirect)
      when :v4, :v3
        return :denied if response.unauthorized? || response.forbidden?
        return :not_found if response.not_found?
        return :allowed if response.successful?
      else
        raise ArgumentError, "unknown interface #{interface.inspect}"
      end

      raise "unrecognised response: HTTP #{response.status}#{" to #{response.location}" if response.redirect?}, flash #{flash.to_h.inspect}"
    end
  end

  module DSL
    # One example per surface and persona ("web: allows manager", "v4: denies
    # admin"), checking `described_class.new(context, record).public_send(rule)`.
    # The web context is the user; the v4 context is what v4 controllers pass,
    # a user wrapped with a token scoped `v4_scopes`.
    #
    # record:      ->(event) { ... } or ->(event, user) { ... } builds the record
    #              the rule is asked about
    # web:         personas who pass on the web (leave out to skip the web)
    # v4:          personas who pass in v4 (leave out to skip v4)
    # v4_scopes:   the v4 token's scopes
    # v4_resource: the controller's admin_scope_resource, for admin:<resource>:<level>
    # pending:     { persona => "ticket: why" } on every surface, or
    #              { web: { persona => "ticket: why" } } on one
    def rule_matrix(rule, record:, web: nil, v4: nil, v4_scopes: "read write", v4_resource: nil, pending: {}, personas: PERSONAS, org: nil)
      surfaces = { web:, v4: }.compact
      raise ArgumentError, "pass web:, v4: or both" if surfaces.empty?

      pending_by_surface = surfaces.keys.index_with { |surface| pending.except(:web, :v4).merge(pending.fetch(surface, {})) }
      authz_check_personas!(surfaces.values.flatten + pending_by_surface.values.flat_map(&:keys) + personas)

      surfaces.each do |surface, allowed|
        personas.each do |persona|
          passes = allowed.include?(persona)
          reason = pending_by_surface[surface][persona]

          it "#{surface}: #{passes ? "allows" : "denies"} #{persona.to_s.tr("_", " ")}" do
            pending(reason) if reason

            event = org ? instance_exec(&org) : authz_org
            user = authz_user(persona, event)
            built = record.arity == 2 ? instance_exec(event, user, &record) : instance_exec(event, &record)
            result = authz_rule_result(rule, built, user, surface:, v4_scopes:, v4_resource:)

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
    # denied_flash:     the controller's own refusal message, if it has one
    # allowed_redirect: a Regexp for the path of a redirect that means "allowed"
    # authorizes:       ->(event) { [:rule?, record] }, run after the request:
    #                   the request must have checked that rule on that record
    #                   (with either gem, aliases resolved), so a page that
    #                   checks the wrong thing fails
    def role_matrix(interface:, allowed:, not_found: [], pending: {}, personas: PERSONAS, org: nil, denied_flash: nil, allowed_redirect: nil, authorizes: nil, &request)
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

          outcome = authz_outcome(interface, denied_flash:, allowed_redirect:)
          expect(outcome).to eq(expected), "expected #{persona} to be #{expected}, got #{outcome} (HTTP #{response.status})"

          if authorizes && user && expected != :not_found
            rule, target = instance_exec(event, &authorizes)
            name = ->(record) { record.is_a?(Module) ? record.name : "#{record.class}##{record.try(:id)}" }
            expect(authz_checked?(checks, rule, target)).to be(true), "expected the request to check #{rule} on #{name.call(target)}, it checked #{checks.map { |r, record| "#{r} on #{name.call(record)}" }}"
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
