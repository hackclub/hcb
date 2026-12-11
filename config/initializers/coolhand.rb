# frozen_string_literal: true

# Only receipt workloads opt in to Coolhand capture. Other requests, including card-grant pre-authorizations
# with signed screenshot URLs, must not be captured.
api_key = Credentials.fetch(:COOLHAND, :API_KEY)

Coolhand.configure do |config|
  config.api_key = api_key
  # No key (development, fork CI): don't patch Net::HTTP at all. Never in tests, even with a key (CI syncs the
  # repo's secrets): specs must not send to Coolhand, and the patch would be made before WebMock swaps Net::HTTP,
  # so it would not see the requests a spec stubs. A spec that exercises Coolhand turns it on itself.
  config.enabled = api_key.present? && !Rails.env.test?
  config.capture = false
  config.environment = Rails.env.to_s
  config.silent = !Rails.env.development?
  # Receipt files go to the LLM as base64 data URIs and would often exceed the default 1 MB cap, which
  # replaces the logged request with a placeholder instead of the prompt.
  config.max_captured_body_bytes = 4_000_000
end
