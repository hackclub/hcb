# frozen_string_literal: true

require_relative "boot"

require "rails/all"
require_relative "../app/lib/credentials"
require_relative "../app/middleware/set_current_request_ip"
require_relative "../app/middleware/opt_out_csp_for_mounted_engines"
require_relative "../app/middleware/mcp_receipt_upload_size_limit"
require_relative "../app/middleware/posthog_proxy_size_limit"
require_relative "../app/middleware/own_api_request_id"

# Require the gems listed in Gemfile, including any gems
# you've limited to :test, :development, or :production.
Bundler.require(*Rails.groups)

Dotenv.load if Rails.env.development?

module Bank
  class Application < Rails::Application
    # Initialize configuration defaults for originally generated Rails version.
    config.load_defaults 8.1

    Credentials.load if ENV["DOPPLER_TOKEN"]

    config.action_mailer.default_url_options = {
      host: Credentials.fetch(:LIVE_URL_HOST)
    }

    # SMTP config
    config.action_mailer.smtp_settings = {
      user_name: Credentials.fetch(:SMTP, :USERNAME),
      password: Credentials.fetch(:SMTP, :PASSWORD),
      address: Credentials.fetch(:SMTP, :ADDRESS),
      domain: Credentials.fetch(:SMTP, :DOMAIN),
      port: Credentials.fetch(:SMTP, :PORT),
      authentication: :plain
    }

    # Settings in config/environments/* take precedence over those specified here.
    # Application configuration can go into files in config/initializers
    # -- all .rb files in that directory are automatically loaded after loading
    # the framework and any gems in your application.

    # Customize generators...
    config.generators do |g|
      g.test_framework false
    end

    config.react.camelize_props = true

    config.active_support.cache_format_version = 7.1

    # Please, add to the `ignore` list any other `lib` subdirectories that do
    # not contain `.rb` files, or that should not be reloaded or eager loaded.
    # Common ones are `templates`, `generators`, or `middleware`, for example.
    config.autoload_lib(ignore: %w[assets tasks rubocop])
    config.eager_load_paths << "#{config.root}/spec/mailers/previews"

    config.action_view.form_with_generates_remote_forms = false

    config.exceptions_app = routes

    config.to_prepare do
      Doorkeeper::AuthorizationsController.layout "application"

      # Doorkeeper doesn't read `resource` (RFC 8707); MCP sign-ins are checked
      # against it (see the PreAuthorization patch in config/initializers/doorkeeper.rb).
      Doorkeeper::AuthorizationsController.prepend(Module.new do
        private

        def pre_auth_params
          resource = params[:resource]
          super.merge(resource: resource.is_a?(Array) ? resource.map(&:to_s) : resource&.to_s)
        end
      end)
    end

    # Track request IP for all requests
    config.middleware.insert_after ActionDispatch::RemoteIp, SetCurrentRequestIp

    # Must sit inside SecureHeaders::Middleware (which is at position 0) so the
    # opt-out is recorded before the CSP header is built on the way out.
    config.middleware.insert_after ActionDispatch::RemoteIp, OptOutCspForMountedEngines

    # Ahead of Rack::MethodOverride, which parses multipart bodies (see the class).
    config.middleware.insert_before ActionDispatch::RequestId, OwnApiRequestId
    config.middleware.insert_before Rack::MethodOverride, McpReceiptUploadSizeLimit
    config.middleware.insert_before Rack::MethodOverride, PosthogProxySizeLimit

    config.active_storage.variant_processor = :mini_magick

    # TODO: Pre-load grape API
    # ::API::V3.compile!

    config.action_mailer.deliver_later_queue_name = "critical"
    config.action_mailbox.queues.routing = "default"
    config.action_mailbox.queues.incineration = "low"
    config.active_storage.queues.analysis = "low"
    config.active_storage.queues.purge = "low"
    config.active_storage.queues.mirror = "low"

    # console1984 / audits1984
    config.console1984.ask_for_username_if_empty = true
    config.console1984.incinerate = false

    # Custom configuration for application-wide constants
    #
    # Usually, it's best to locate constants within the class/module it's used.
    # However, some constants don't really have a "home" within the codebase.
    # Thus, they're configured in the `config/constants.yml` file. Updating this
    # file will require a server restart to take effect.
    #
    # Usage: `Rails.configuration.constants[:key]`
    #
    # https://guides.rubyonrails.org/configuring.html#custom-configuration
    config.constants = config_for(:constants)

    # See https://jordanhollinger.com/2023/11/11/rails-strict-loading/ for context
    config.active_record.action_on_strict_loading_violation = :log

    # setting up ActiveRecord's encryption: https://guides.rubyonrails.org/active_record_encryption.html#setup
    config.active_record.encryption.primary_key = Credentials.fetch(:ACTIVE_RECORD, :ENCRYPTION, :PRIMARY_KEY)
    config.active_record.encryption.deterministic_key = Credentials.fetch(:ACTIVE_RECORD, :ENCRYPTION, :DETERMINISTIC_KEY)
    config.active_record.encryption.key_derivation_salt = Credentials.fetch(:ACTIVE_RECORD, :ENCRYPTION, :KEY_DERIVATION_SALT)

    if Rails.env.test? && config.active_record.encryption.values_at(:primary_key, :deterministic_key, :key_derivation_salt).none?
      # https://github.com/rails/rails/blob/8174a486bc3d2a720aaa4adb95028f5d03857d1e/activerecord/lib/active_record/railties/databases.rake#L527-L531
      primary_key = SecureRandom.alphanumeric(32)
      deterministic_key = SecureRandom.alphanumeric(32)
      key_derivation_salt = SecureRandom.alphanumeric(32)

      warn(<<~LOG)
        ⚠️ Using temporary ActiveRecord::Encryption credentials
        \tprimary_key: #{primary_key.inspect}
        \tdeterministic_key: #{deterministic_key.inspect}
        \tkey_derivation_salt: #{key_derivation_salt.inspect}
      LOG

      config.active_record.encryption.primary_key = primary_key
      config.active_record.encryption.deterministic_key = deterministic_key
      config.active_record.encryption.key_derivation_salt = key_derivation_salt
    end

    # CSV previews, drawn in-process by libvips. csv_preview treats every file as untrusted:
    # it reads at most the first 2 MiB, never starts a process and never decodes images.
    config.active_storage.previewers.unshift CsvPreview::ActiveStoragePreviewer

    config.active_support.deprecation = :notify

    config.action_controller.include_all_helpers = false

  end
end
