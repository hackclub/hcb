# frozen_string_literal: true

require "google/apis/admin_directory_v1"
require "googleauth"
require "googleauth/stores/file_token_store"

# Google::Apis.logger is Rails.logger, so leave test's log level alone
Google::Apis.logger.level = Rails.env.production? ? Logger::FATAL : Logger::DEBUG unless Rails.env.test?

# Otherwise HTTPClient waits 60 seconds to connect, 120 to send and 60 to receive
# (see config/initializers/faraday.rb).
Google::Apis::ClientOptions.default.open_timeout_sec = 5
Google::Apis::ClientOptions.default.send_timeout_sec = 20
Google::Apis::ClientOptions.default.read_timeout_sec = 20
