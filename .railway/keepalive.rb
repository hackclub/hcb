# frozen_string_literal: true

require "net/http"

# Keeps a Railway preview awake past Railway's fixed ~5-10 minute Serverless
# sleep window by sending lightweight private pings for `window` seconds after
# the last real request, then going silent so Railway puts the services to sleep.
class PreviewKeepalive
  DEFAULT_MINUTES = 50
  DEFAULT_INTERVAL = 240 # seconds; safely under Railway's 5-minute inactivity check

  class Middleware
    def initialize(app, keepalive)
      @app = app
      @keepalive = keepalive
    end

    def call(env)
      @keepalive.touch!
      @app.call(env)
    end

  end

  def initialize(
    window:,
    interval: DEFAULT_INTERVAL,
    gate_host: nil,
    gate_internal_host: nil,
    oauth_host: nil,
    redis_url: ENV["REDIS_URL"],
    clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) },
    pinger: nil
  )
    @window = window.to_f
    @interval = interval.to_f
    @gate_host = gate_host.to_s.empty? ? nil : gate_host
    @gate_internal_host = gate_internal_host.to_s.empty? ? nil : gate_internal_host
    @oauth_host = oauth_host.to_s.empty? ? nil : oauth_host
    @redis_url = redis_url.to_s.empty? ? nil : redis_url
    @clock = clock
    @pinger = pinger || method(:ping_services)
    @mutex = Mutex.new
    @cond = ConditionVariable.new
    now = @clock.call
    @last_request_at = now
    @last_ping_at = now
    @parked = false
    @stopped = false
    @thread = nil
  end

  def start
    return unless @window.positive?

    @mutex.synchronize do
      return if @stopped || @thread&.alive?

      now = @clock.call
      @last_request_at = now
      @last_ping_at = now
      @thread = Thread.new do
        Thread.current.name = "railway-keepalive"
        run_loop
      end
    end
  end

  def touch!
    @mutex.synchronize do
      @last_request_at = @clock.call
      @cond.signal if @parked
    end
  end

  def stop
    thread = @mutex.synchronize do
      @stopped = true
      @cond.broadcast
      @thread
    end
    thread&.join(1)
  end

  private

  def run_loop
    loop do
      should_ping = @mutex.synchronize do
        break nil if @stopped

        now = @clock.call
        remaining = @window - (now - @last_request_at)
        if remaining <= 0
          @parked = true
          @cond.wait(@mutex)
          @parked = false
          next false
        end

        since_ping = now - @last_ping_at
        if since_ping < @interval
          @cond.wait(@mutex, [@interval - since_ping, remaining].min)
          next false
        end

        @last_ping_at = now
        true
      end
      break if should_ping.nil?
      next unless should_ping

      begin
        @pinger.call
      rescue => e
        warn "[railway] keepalive ping failed (#{e.class})"
      end
    end
  end

  def ping_services
    ping_postgres
    ping_redis
    gate_ok = ping_http(@gate_internal_host, 4180, "/oauth2/auth", "Host" => @gate_host) if @gate_internal_host && @gate_host
    ping_http(@oauth_host, 4180, "/ping") if @oauth_host && !gate_ok
  end

  def ping_postgres
    return unless defined?(ActiveRecord::Base)

    ActiveRecord::Base.connection_pool.with_connection { |conn| conn.select_value("SELECT 1") }
  rescue => e
    warn "[railway] keepalive postgres ping failed (#{e.class})"
  end

  def ping_redis
    return unless @redis_url

    require "redis"
    redis = Redis.new(url: @redis_url, connect_timeout: 2, read_timeout: 2, write_timeout: 2)
    begin
      redis.ping
    ensure
      redis.close
    end
  rescue => e
    warn "[railway] keepalive redis ping failed (#{e.class})"
  end

  def ping_http(host, port, path, headers = {})
    response = Net::HTTP.start(host, port, open_timeout: 2, read_timeout: 2) do |http|
      http.request(Net::HTTP::Get.new(path, headers))
    end
    response.code.to_i < 500
  rescue => e
    warn "[railway] keepalive ping to #{host}:#{port}#{path} failed (#{e.class})"
    false
  end

end
