# frozen_string_literal: true

require "google/apis/admin_directory_v1"
require "googleauth"
require "googleauth/stores/file_token_store"

google_apis_log_level = if Rails.env.production?
                          Logger::FATAL
                        elsif Rails.env.test?
                          Logger::WARN
                        else
                          Logger::DEBUG
                        end

Google::Apis.logger = Logger.new($stderr, level: google_apis_log_level)
