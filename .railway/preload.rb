# frozen_string_literal: true

# Preview settings shared by the build and server. Keep the application checkout untouched.
require "/app/config/boot" # bundler and bootsnap first, so the requires below skip a scan of every gem's lib dir
require "active_support"
ActiveSupport.on_load(:before_initialize) do |app|
  # Code changes always deploy a new image. Skip per-request file checks.
  app.config.enable_reloading = false
  app.config.active_record.verbose_query_logs = false
  app.config.active_record.dump_schema_after_migration = false # match production and leave the image schema intact
  app.config.active_record.migration_error = false # don't 500 over pending migrations
  app.config.consider_all_requests_local = false # public: no debug pages, so no web-console either
end
ActiveSupport.on_load(:after_initialize) do
  Rack::MiniProfiler.config.enabled = false if defined?(Rack::MiniProfiler)

  # HCB excludes every Ahoy visit. Check the bot list without compiling the
  # device and OS patterns on the first login, before that exclusion runs.
  Ahoy.bot_detection_version = 1 if defined?(Ahoy) && Ahoy.exclude_method
end
