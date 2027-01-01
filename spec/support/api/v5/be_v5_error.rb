# frozen_string_literal: true

# expect(response).to be_v5_error(422, "invalid_state")
# expect(response).to be_v5_error(404, "not_found", param: "organization_id")
#
# Checks the status, the code and the whole shape of the body. Without `param:`,
# the error must not name one.
module BeV5Error
  ENTRY_CODES = %w[missing invalid unknown already_exists too_long too_short out_of_range].freeze

  # The fields a code may add of its own
  EXTRA_FIELDS = {
    "idempotency_key_reused"  => %w[resource_id],
    "insufficient_scope"      => %w[required_scope],
    "payment_limit_exceeded"  => %w[limit_cents],
    "confirmation_required"   => %w[confirmation],
    "confirmation_pending"    => %w[confirmation],
    "invalid_state"           => %w[status],
    "user_profile_incomplete" => %w[missing],
    "report_not_ready"        => %w[reasons],
  }.freeze

  def self.problems(response, status, code, param)
    body = response.parsed_body
    return ["the body isn't { \"error\": { … } }"] unless body.is_a?(Hash) && body.keys == ["error"] && body["error"].is_a?(Hash)

    error = body["error"]
    unexpected = error.keys - %w[code message param errors] - EXTRA_FIELDS.fetch(error["code"], [])

    [
      ("the status is #{response.status}" if response.status != status),
      ("the content type is #{response.media_type}" if response.media_type != "application/json"),
      ("the code is #{error["code"].inspect}" if error["code"] != code),
      ("the param is #{error["param"].inspect}" if error["param"] != param || (param.nil? && error.key?("param"))),
      ("there is no message" unless error["message"].is_a?(String) && error["message"].present?),
      ("it has unexpected fields: #{unexpected.join(", ")}" if unexpected.any?),
      *(entry_problems(error) if error.key?("errors")),
    ].compact
  end

  def self.entry_problems(error)
    entries = error["errors"]
    return ["`errors` doesn't list several parameters"] unless entries.is_a?(Array) && entries.many?

    [
      ("`errors` is only for validation_failed and invalid_request" unless error["code"].in?(%w[validation_failed invalid_request])),
      ("an entry has unexpected fields" if entries.any? { |entry| (entry.keys - %w[param code message]).any? }),
      ("an entry has an unknown code" unless entries.all? { |entry| entry["code"].in?(ENTRY_CODES) }),
      ("an entry has no message" unless entries.all? { |entry| entry["message"].present? }),
      ("the first entry doesn't repeat the top level" if entries.first.values_at("param", "message") != error.values_at("param", "message")),
    ]
  end
end

RSpec::Matchers.define :be_v5_error do |status, code, param: nil|
  match { |response| (@problems = BeV5Error.problems(response, status, code, param)).empty? }

  failure_message { |response| "expected a #{status} #{code} error, but #{@problems.join("; ")}\n#{response.body}" }
end
