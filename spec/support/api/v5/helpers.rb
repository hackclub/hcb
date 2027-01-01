# frozen_string_literal: true

# Calls the v5 API from specs:
#
#   token = v5_token(user, scopes: "tags:write")
#   v5_request "tags.update", path_params: { id: tag.public_id }, body: { label: "Travel" }, token:
#   expect(response).to have_http_status(:ok)
#
# Every response is checked against the operation's documentation, so a field
# nobody documented fails the spec.
#
# V5_TRANSPORT=mcp sends the same requests the way an AI app does. Operations AI
# apps can't use are skipped then, and anything that needs the user's approval
# gets it, unless the spec passes `approve: false`.
module V5Helpers
  def self.mcp? = ENV["V5_TRANSPORT"] == "mcp"

  # What HCB itself does is recorded as done by this account
  def v5_system_user = User.find_by(id: User::SYSTEM_USER_ID) || create(:user, :make_admin, id: User::SYSTEM_USER_ID)

  # A user who belongs to nothing
  def v5_outsider = create(:user)

  def v5_authorization(user, scopes:, organizations: :all, payment_limit_cents: nil, first_party: false, mcp: V5Helpers.mcp? && !first_party, kind: :oauth, **attributes)
    scopes = Array(scopes).flat_map(&:split)
    # AI apps never get bank details, so those specs stay on HTTP
    mcp = false if scopes.include?("payment_details:read") || kind.to_sym == :personal_access_token
    scopes |= ["mcp"] if mcp

    authorization = ApiAuthorization.new(user:, kind:, scopes: scopes.join(" "), payment_limit_cents:, all_organizations: organizations == :all, **attributes)
    authorization.application = v5_application(first_party:, mcp:) if kind.to_sym == :oauth
    authorization.assign_attributes({ name: "Script", expires_at: 30.days.from_now }.merge(attributes)) if kind.to_sym == :personal_access_token
    Array(organizations).each { |event| authorization.api_authorization_organizations.build(event:) } if organizations != :all
    # A spec can limit a token to an organization its user can't see
    authorization.save!(validate: organizations == :all)
    authorization
  end

  def v5_token(user, **) = v5_token_for(v5_authorization(user, **))

  def v5_token_for(authorization)
    # Doorkeeper keeps only a hash, so the token is remembered here
    token = create(:api_token, user: authorization.user, api_authorization: authorization, application_id: authorization.application_id, scopes: authorization.scopes, expires_in: 1.day)
    token.plaintext_token
  end

  def v5_application(first_party: false, mcp: false)
    v5_system_user
    if mcp
      Flipper.enable(:mcp_v5_2026)
      return McpService::OauthApplication.find_or_create!
    end

    Doorkeeper::Application.find_or_create_by!(name: first_party ? "HCB Mobile" : "Budget Buddy") do |application|
      application.assign_attributes(redirect_uri: "https://app.example.com/callback", scopes: (Api::V5::Openapi::Loader.scopes - ["mcp"]).join(" "),
                                    first_party:, trusted: true, api_version: 5, owner: User.system_user)
    end
  end

  # The API's answer, whichever way it came
  def response = @v5_response || super

  def v5_request(operation_id, path_params: {}, query: {}, body: nil, token: nil, idempotency_key: nil, confirmation_id: nil, approve: true, file: nil, headers: {})
    operation = Api::V5::OperationRegistry.fetch(operation_id)
    record = token && ApiToken.by_token(token)
    @v5_response = nil

    if record&.mcp?
      skip "AI apps can't use #{operation_id}" unless operation.mcp?
      v5_mcp_request(operation, record, path_params:, query:, body:, confirmation_id:, approve:)
    else
      v5_http_request(operation, path_params:, query:, body:, token:, idempotency_key:, file:, headers:)
    end

    v5_check_response(operation)
    response
  end

  # The body of the last response, with symbol keys
  def v5_body = response.parsed_body.deep_symbolize_keys

  def v5_ids = v5_body.fetch(:data).pluck(:id)

  def v5_http_request(operation, path_params:, query:, body:, token:, idempotency_key:, file:, headers:)
    idempotency_key ||= SecureRandom.uuid if operation.idempotency == :required && idempotency_key != false
    headers = { "Authorization" => token && "Bearer #{token}", "Idempotency-Key" => idempotency_key || nil, **headers }.compact
    path = Api::V5::InternalRequest.path(operation, path_params) + Api::V5::InternalRequest.query_string(query)
    return public_send(operation.method.downcase, path, params: { file: }, headers:) if file

    headers["Content-Type"] ||= "application/json" unless operation.get?
    params = body.is_a?(String) ? body : (body || {}).to_json unless operation.get?
    public_send(operation.method.downcase, path, params:, headers:)
  end

  def v5_mcp_request(operation, token, path_params:, query:, body:, confirmation_id:, approve:)
    context = Api::V5::Mcp::Dispatcher::Context.new(user: token.user, token:, remote_ip: "203.0.113.7", base_url: "http://www.example.com")
    dispatcher = Api::V5::Mcp::Dispatcher.new(context, tool: operation.get? ? "hcb_api_read" : "hcb_api_write")
    send = lambda do |id|
      Current.role_at_least_cache = nil
      query = { limit: Api::V5::Pagination::DEFAULT_LIMIT }.merge(query) if operation.paginated?
      status, response_headers, json = dispatcher.request(operation, path_params:, query:, body:, confirmation_id: id)
      @v5_response = ActionDispatch::TestResponse.new(status, response_headers, [json])
    end
    send.call(confirmation_id)
    return if confirmation_id || !approve || !operation.confirmed?

    confirmation = v5_body.dig(:error, :confirmation)
    return if confirmation.nil?

    v5_approve(confirmation[:id])
    send.call(confirmation[:id])
  end

  def v5_approve(id) = ApiConfirmation.find_by_public_id!(id).answer!(:approved, session: nil)

  def v5_check_response(operation)
    body = response.parsed_body
    schema = response.successful? ? Api::V5::Openapi::Loader.response_schema(operation, strict: true) : Api::V5::Openapi::Loader.error_schema
    return if schema.nil?

    problems = Api::V5::SchemaValidator.problems(schema, body)
    raise "#{operation.id} answered something it doesn't document: #{problems.pluck(:message).join(" ")}\n#{JSON.pretty_generate(body)}" if problems.any?

    expected = operation.documentation.dig("response", "status") || 200
    raise "#{operation.id} answered #{response.status}, but documents #{expected}" if response.successful? && response.status != expected && response.headers["Idempotent-Replayed"].nil?
  end
end

# expect { … }.to emit_v5_event("tag.updated").for(tag)
RSpec::Matchers.define :emit_v5_event do |type|
  supports_block_expectations
  chain(:for) { |record| @record = record }
  chain(:with_id) { |id| @id = id }

  define_method(:events) do
    scope = ApiEvent.where(event_type: type)
    scope = scope.where(resource_public_id: @id) if @id
    scope = scope.where(subject_type: @record.class.polymorphic_name, subject_id: @record.id) if @record
    scope
  end

  match do |block|
    before = events.ids
    block.call
    # One per organization it belongs to
    written = events.where.not(id: before)
    @count = written.count
    @count.positive? && written.group(:event_id).count.values.all?(1)
  end

  match_when_negated do |block|
    before = events.ids
    block.call
    (@count = events.where.not(id: before).count).zero?
  end

  failure_message { "expected one #{type} event, got #{@count}" }
  failure_message_when_negated { "expected no #{type} event, got #{@count}" }
end

RSpec.configure do |config|
  config.include V5Helpers, v5: true
  config.before(v5: true) { v5_system_user }
end
