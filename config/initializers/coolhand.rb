# frozen_string_literal: true

# Coolhand (https://coolhandlabs.com) monitors our LLM calls and collects feedback on them. It patches Net::HTTP and
# captures every request to an LLM host (OpenAI, Anthropic, and so on), so all of the app's LLM traffic is
# monitored, with no wrapping at the call sites. Squishling's Coolhand outer-loop agent is picked up automatically once this
# is configured, and files each squished call under a workload of its own.
api_key = Credentials.fetch(:COOLHAND, :API_KEY)

Coolhand.configure do |config|
  config.api_key = api_key
  # No key (development, fork CI): don't patch Net::HTTP at all. Never in tests, even with a key (CI syncs the
  # repo's secrets): specs must not send to Coolhand, and the patch would be made before WebMock swaps Net::HTTP,
  # so it would not see the requests a spec stubs. A spec that exercises Coolhand turns it on itself.
  config.enabled = api_key.present? && !Rails.env.test?
  config.environment = Rails.env.to_s
  config.silent = !Rails.env.development?
  # Receipt files go to the LLM as base64 data URIs and would often exceed the default 1 MB cap, which
  # replaces the logged request with a placeholder instead of the prompt.
  config.max_captured_body_bytes = 4_000_000
end
