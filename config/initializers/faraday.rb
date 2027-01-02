# frozen_string_literal: true

# Net::HTTP waits 60 seconds unless told otherwise. In a web request, Rack::Timeout
# (config/initializers/rack_timeout.rb) gives up at 30, and its exception descends
# from Exception, so it skips every `rescue Faraday::Error` and `rescue => e`.
#
# This also covers gems that use Faraday without setting a timeout, like Airrecord.
# A client that needs something else sets its own `options.timeout`, which wins.
Faraday.default_connection_options = { request: { open_timeout: 5, timeout: 20 } }
