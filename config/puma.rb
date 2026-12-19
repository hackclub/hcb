# frozen_string_literal: true

# This configuration file will be evaluated by Puma. The top-level methods that
# are invoked here are part of Puma's configuration DSL. For more information
# about methods provided by the DSL, see https://puma.io/puma/Puma/DSL.html.
#
# Puma starts a configurable number of processes (workers) and each process
# serves each request in a thread from an internal thread pool.
#
# You can control the number of workers using ENV["WEB_CONCURRENCY"]. You
# should only set this value when you want to run 2 or more workers. The
# default is already 1. You can set it to `auto` to automatically start a worker
# for each available processor.
#
# The ideal number of threads per worker depends both on how much time the
# application spends waiting for IO operations and on how much you wish to
# prioritize throughput over latency.
#
# As a rule of thumb, increasing the number of threads will increase how much
# traffic a given process can handle (throughput), but due to CRuby's
# Global VM Lock (GVL) it has diminishing returns and will degrade the
# response time (latency) of the application.
#
# The default is set to 3 threads as it's deemed a decent compromise between
# throughput and latency for the average Rails application.
#
# Any libraries that use a connection pool or another resource pool should
# be configured to provide at least as many connections as the number of
# threads. This includes Active Record's `pool` parameter in `database.yml`.
threads_count = ENV.fetch("RAILS_MAX_THREADS", 3)
threads threads_count, threads_count

# Specifies the `port` that Puma will listen on to receive requests; default is 3000.
port ENV.fetch("PORT", 3000)

# Allow puma to be restarted by `bin/rails restart` command.
plugin :tmp_restart

# Run the Solid Queue supervisor inside of Puma for single-server deployments.
plugin :solid_queue if ENV["SOLID_QUEUE_IN_PUMA"]

# Specify the PID file. Defaults to tmp/pids/server.pid in development.
# In other environments, only set the PID file if requested.
pidfile ENV["PIDFILE"] if ENV["PIDFILE"]

# this shouldn't be needed anymore once we upgrade to Puma 7
preload_app! unless ENV.fetch("RAILS_ENV", "development") == "development"

# Report stats to AppSignal
plugin :appsignal

# Send an AppSignal heartbeat check-in every 30 seconds for as long as this
# Puma process is alive, so that AppSignal can alert when an app server (or
# Puma on it) goes down. The identifier is the hostname, so each server
# needs a matching heartbeat check-in set up in AppSignal.
#
# The heartbeat thread is started here, rather than in an initializer, so that
# only the web server sends it: a console, rake task or Sidekiq process on the
# same host would otherwise keep the check-in alive while Puma is down. With
# more than one worker this runs in Puma's master process, which lives for as
# long as the server does.
after_booted do
  if defined?(Appsignal) && Appsignal.active?
    require "socket"
    Appsignal::CheckIn.heartbeat(Socket.gethostname, continuous: true)
  end
end

require_relative "../app/lib/credentials"

Credentials.load if ENV["DOPPLER_TOKEN"]

# https://docs.appsignal.com/ruby/integrations/puma.html#usage-with-preload_app
# Add this before_fork callback to stop the minutely probes in the Puma main process
before_fork do
  Appsignal::Probes.stop
end

# Add this on_worker_boot callback to start the minutely probes in the Puma worker processes
on_worker_boot do
  Appsignal::Probes.start
end
