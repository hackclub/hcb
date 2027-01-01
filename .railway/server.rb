# frozen_string_literal: true

started = ENV.fetch("PREVIEW_BOOT_AT").to_f
ruby_started = Time.now.to_f
host = ENV.fetch("PREVIEW_GATE_HOST")
dashboard_token = ENV.delete("RAILWAY_API_TOKEN")
keepalive = nil

# Overlap database preparation and file reads with gem loading. Reap the
# short-lived prefetch jobs without blocking the server on an optional cache.
database = Process.spawn("bash", File.join(__dir__, "prepare-db.sh"))
prefetch = lambda do |list, *args|
  next unless File.size?(list)

  pid = Process.spawn("xargs", "-d", "\n", *args, in: list, out: File::NULL, err: File::NULL)
  Process.detach(pid)
rescue SystemCallError => e
  warn "[railway] skipping file prefetch (#{e.class})"
end
prefetch.call("tmp/railway-boot-paths.txt", "-P16", "-n256", "stat", "--printf=", "--")
prefetch.call("tmp/railway-boot-files.txt", "-P32", "-n128", "cat", "--")

require_relative "preload"
preloaded = Time.now.to_f

ActiveSupport.on_load(:before_initialize) do |app|
  # Railway terminates TLS at the edge. Use the actual preview host for
  # redirects, secure cookies, CSRF origin checks and generated links.
  app.config.hosts.replace([host])
  app.config.assume_ssl = true
  app.config.force_ssl = true
  app.config.ssl_options = { hsts: false }
  app.middleware.delete(WebConsole::Middleware) if defined?(WebConsole::Middleware)

  if ENV["RAILWAY_ENVIRONMENT_NAME"] == "preview-base"
    require_relative "dashboard"
    app.middleware.insert_after ActionDispatch::HostAuthorization, PreviewDashboard, dashboard_token, host
  end

  require_relative "keepalive"
  keepalive_minutes = ENV.fetch("PREVIEW_KEEPALIVE_MINUTES", PreviewKeepalive::DEFAULT_MINUTES.to_s).to_f
  if keepalive_minutes.positive?
    keepalive = PreviewKeepalive.new(
      window: keepalive_minutes * 60,
      gate_host: host,
      gate_internal_host: ENV.fetch("PREVIEW_GATE_INTERNAL_HOST", "gate.railway.internal"),
      oauth_host: ENV["PREVIEW_OAUTH_HOST"]
    )
    app.middleware.insert_after ActionDispatch::HostAuthorization, PreviewKeepalive::Middleware, keepalive
    at_exit { keepalive.stop }
  end

  # Initializers may read the database, so a failed migration must stop startup.
  loaded = Time.now.to_f
  cpu = Process.times
  abort "[railway] database setup failed" unless Process.wait2(database).last.success?
  schema_wait = Time.now.to_f - loaded
  puts format("[railway] Ruby %.3fs, preload %.3fs, CPU through gem loading %.3fs user / %.3fs system",
              ruby_started - started, preloaded - ruby_started, cpu.utime, cpu.stime)
  puts format("[railway] loaded gems in %.3fs, waited %.3fs for schema", loaded - started, schema_wait)
  $stdout.flush
end

ActiveSupport.on_load(:after_initialize) do |app|
  app.routes.default_url_options.merge!(host: host, protocol: "https")
  app.config.action_mailer.default_url_options.merge!(host: host, protocol: "https")
  WebAuthn.configure { |config| config.allowed_origins = ["https://#{host}"] }
  keepalive&.start
  puts format("[railway] initialized Rails after %.3fs (GC %.3fs)", Time.now.to_f - started, GC.stat(:time) / 1000.0)
  $stdout.flush
end
