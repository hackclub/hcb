# frozen_string_literal: true

# Calls the v5 API from specs:
#
#   token = v5_token(user, scopes: "tags:write")
#   v5_request "tags.update", path_params: { id: tag.public_id }, body: { label: "Travel" }, token:
#   expect(response).to have_http_status(:ok)
#
# Every response is checked against the operation's documentation, so a field
# nobody documented fails the spec.
module V5Helpers
  # What a user approved. `mcp: true` is an AI app, and `organizations:` limits it
  # to some of theirs.
  def v5_authorization(user, scopes:, organizations: :all, mcp: false, first_party: false, **attributes)
    scopes = Array(scopes).flat_map(&:split)
    application = mcp ? v5_mcp_application : v5_application(first_party:)
    limited = organizations == :all ? [] : Array(organizations)

    create(:api_authorization, user:, application:, scopes: [*scopes, *("mcp" if mcp)].join(" "), all_organizations: limited.empty?, organizations: limited, **attributes)
  end

  # Doorkeeper only keeps a hash, so this returns the token itself
  def v5_token(user, **) = v5_token_for(v5_authorization(user, **))

  def v5_token_for(authorization, scopes: authorization.scopes)
    create(:api_token, user: authorization.user, api_authorization: authorization, application_id: authorization.application_id, scopes:).plaintext_token
  end

  def v5_application(first_party: false)
    Doorkeeper::Application.find_by(api_version: 5, first_party:) || create(:oauth_application, :v5, first_party:)
  end

  def v5_mcp_application
    Flipper.enable(:mcp_v5_2026)
    create(:user, id: User::SYSTEM_USER_ID, email: User::SYSTEM_USER_EMAIL) unless User.exists?(User::SYSTEM_USER_ID)
    McpService::OauthApplication.find_or_create!
  end

  def v5_request(operation_id, path_params: {}, query: {}, body: nil, token: nil, headers: {})
    operation = Api::V5::OperationRegistry.fetch(operation_id)
    path = operation.path_template.gsub(/\{(\w+)\}/) { path_params.fetch(Regexp.last_match(1).to_sym) }
    # Lists are separated by commas
    query = query.transform_values { |value| value.is_a?(Array) ? value.join(",") : value }
    path += "?#{query.to_query}" if query.any?
    headers = { "Authorization" => token && "Bearer #{token}", **headers }.compact

    if operation.get?
      get(path, headers:)
    else
      params = body.is_a?(String) ? body : (body || {}).to_json
      public_send(operation.method.downcase, path, params:, headers: { "Content-Type" => "application/json", **headers })
    end

    v5_check_response(operation)
    response
  end

  # The body of the last response, with symbol keys
  def v5_body = response.parsed_body.deep_symbolize_keys

  def v5_ids = v5_body.fetch(:data).pluck(:id)

  private

  def v5_check_response(operation)
    body = response.parsed_body
    schema = response.successful? ? Api::V5::Openapi::Loader.response_schema(operation, strict: true) : Api::V5::Openapi::Loader.error_schema

    problems = Api::V5::SchemaValidator.problems(schema, body)
    raise "#{operation.id} answered something it doesn't document: #{problems.pluck(:message).join(" ")}\n#{JSON.pretty_generate(body)}" if problems.any?

    expected = operation.documentation.dig("response", "status") || 200
    raise "#{operation.id} answered #{response.status}, but documents #{expected}" if response.successful? && response.status != expected
  end
end

RSpec.configure do |config|
  config.define_derived_metadata(file_path: /\/spec\/(requests\/)?api\/v5\//) { |metadata| metadata[:v5] = true }
  config.include V5Helpers, v5: true
end
