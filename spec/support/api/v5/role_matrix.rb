# frozen_string_literal: true

require_relative "../../authorization_matrix"

# Who can call an operation, for every persona of AuthorizationMatrix and one
# more: limited_manager, whose token only works in another organization.
#
#   v5_role_matrix "tags.update", allowed: :member do |token, event|
#     v5_request "tags.update", path_params: { id: create(:tag, event:).public_id }, body: { label: "New" }, token:
#   end
#
# `allowed:` is the lowest role that may. The organization is private, so anyone
# who isn't on its team gets a 404 (or a 401 without a token), and the rest of the
# team a 403. With `public: true` the organization is public: everyone can read,
# and people outside get a 403 where a write is about something they can see.
#
# Staff are nobody special here: their tokens have no staff scopes.
#
# Anything unusual is passed by hand, as `outcomes: { reader: :allowed }`. The
# outcomes are :allowed, :denied (403), :not_found (404) and :unauthenticated (401).
module V5RoleMatrix
  PERSONAS = [*AuthorizationMatrix::PERSONAS, :limited_manager].freeze
  ROLES = {
    reader: %i[reader member manager parent_reader parent_member parent_manager],
    member: %i[member manager parent_manager],
    manager: %i[manager parent_manager],
    nobody: [],
  }.freeze

  def self.expected(operation, persona, allowed:, public:, outcomes:)
    return outcomes[persona] if outcomes.key?(persona)
    return :unauthenticated if persona == :signed_out && !operation.anonymous?
    return public ? :allowed : :not_found if persona == :signed_out
    return :allowed if allowed == :anyone || ROLES.fetch(allowed).include?(persona)
    return :denied if ROLES[:reader].include?(persona)

    return :not_found unless public

    operation.get? ? :allowed : :denied
  end

  module Helpers
    def v5_outcome
      return :allowed if response.successful?

      error = response.parsed_body["error"]
      case [response.status, error["code"]]
      when [401, "invalid_auth"] then :unauthenticated
      when [403, "not_authorized"] then :denied
      when [404, "not_found"] then :not_found
      else raise "unrecognised response: HTTP #{response.status} #{error}"
      end
    end

    # A token for the persona with only the scopes the operation needs, or nil
    def v5_persona_token(user, persona, scopes, **)
      return if user.nil?

      organizations = persona == :limited_manager ? [create(:event)] : :all
      v5_token(user, scopes:, organizations:, **)
    end
  end

  module DSL
    def v5_role_matrix(operation_id, allowed:, public: false, outcomes: {}, scopes: [], token: {}, personas: PERSONAS, org: nil, flags: [], &request)
      org ||= -> { authz_org(transparent: true) } if public

      personas.each do |persona|
        base = persona == :limited_manager ? :manager : persona

        it "#{operation_id}#{" (public organization)" if public}: #{persona.to_s.tr("_", " ")}", v5: true, **authz_world_metadata(base, org) do
          operation = Api::V5::OperationRegistry.fetch(operation_id)
          expected = V5RoleMatrix.expected(operation, persona, allowed:, public:, outcomes:)
          event, user = authz_world
          flags.each { Flipper.enable(it, event) }

          instance_exec(v5_persona_token(user, persona, operation.scopes - [:none] + Array(scopes), **token), event, user, &request)

          expect(v5_outcome).to eq(expected), "expected #{persona} to be #{expected}, got HTTP #{response.status} #{response.body.first(300)}"
        end
      end
    end
  end
end

RSpec.configure do |config|
  config.include V5RoleMatrix::Helpers, v5: true
  config.extend V5RoleMatrix::DSL, type: :request
end
