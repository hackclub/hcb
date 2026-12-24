# frozen_string_literal: true

require "minitest/autorun"
require "active_support"
require "active_support/core_ext"
require "puma"
require_relative "dashboard"
require_relative "keepalive"

class DashboardTest < Minitest::Test
  USER = { "HTTP_X_AUTH_REQUEST_USER" => "member" }.freeze

  class FakeDashboard < PreviewDashboard
    attr_reader :slept

    def initialize(...)
      super
      @base = "our-env"
    end

    def query(document, variables)
      case document
      when /mutation/
        @slept = variables.fetch(:id)
      when /project\(id/
        services = { "app" => "SUCCESS", "gate" => "SLEEPING", "oauth" => "BUILDING" }.map do |name, status|
          deployment = { "id" => "deploy-#{name}", "status" => status, "meta" => { "branch" => "<branch>" } }
          { "node" => { "serviceName" => name, "serviceId" => name, "latestDeployment" => deployment } }
        end
        env = { "id" => "our-env", "name" => "preview-base", "serviceInstances" => { "edges" => services } }
        { "project" => { "environments" => { "edges" => [{ "node" => env }] } } }
      when /environmentLogs/
        { "environmentLogs" => [{ "message" => "user:alice", "timestamp" => Time.now.iso8601 }] }
      when /variables\(/
        { "variables" => { "OAUTH2_PROXY_GITHUB_USERS" => "member", "OTHER" => "private-setting" } }
      when /estimatedUsage\(/
        { "estimatedUsage" => [] }
      when /usage\(/
        { "usage" => [{ "measurement" => "CPU_USAGE", "value" => 100, "tags" => { "environmentId" => "our-env" } }] }
      else
        raise "Unexpected request"
      end
    end

  end

  def setup
    @dashboard = FakeDashboard.new(->(_) { [200, {}, ["HCB"]] }, "test-token", "gate.test")
    @request = Rack::MockRequest.new(@dashboard)
  end

  def test_separate_dashboard_and_app
    assert_equal "HCB", @request.get("/").body
    assert_equal 403, @request.get("/__dashboard").status
    assert_equal 403, @request.get("/__dashboard/body").status
    assert_equal 404, @request.get("/__dashboard/other", USER).status
    assert_equal "", @request.head("/__dashboard", USER).body
    assert_includes @request.get("/__dashboard", USER).body, "Signed in as member"
    assert_includes @request.get("/__dashboard", "HTTP_X_AUTH_REQUEST_USER" => "<user>").body, "&lt;user&gt;"
    table = @request.get("/__dashboard/body", USER)
    assert_equal "no-store", table["cache-control"]
    %w[alice member &lt;branch&gt; $0.05 awake asleep building].each { |text| assert_includes table.body, text }
    refute_includes table.body, "test-token"
    refute_includes table.body, "private-setting"
  end

  def test_sleep_only_accepts_a_same_origin_form_and_a_current_project_environment
    post = lambda do |data, origin = "https://gate.test"|
      @request.post("/__dashboard/sleep", USER.merge("HTTP_ORIGIN" => origin, input: data,
                                                     "CONTENT_TYPE" => "application/x-www-form-urlencoded"))
    end
    assert_equal 403, @request.post("/__dashboard/sleep", input: "env=our-env").status
    assert_equal 403, post.call("env=our-env", "https://other.test").status
    assert_equal 400, post.call("env=our-env&env=other").status
    assert_equal 404, post.call("env=other").status
    assert_nil @dashboard.slept
    assert_equal 303, post.call("env=our-env").status
    assert_equal "deploy-app", @dashboard.slept
  end

end

class KeepaliveTest < Minitest::Test
  def wait_until(timeout: 1.0)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
    loop do
      return true if yield
      return false if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline

      sleep 0.005
    end
  end

  def test_pings_during_window_stops_when_idle_and_resumes_on_request
    pings = Queue.new
    keepalive = PreviewKeepalive.new(window: 0.09, interval: 0.03, pinger: -> { pings << true })
    middleware = PreviewKeepalive::Middleware.new(->(_) { [200, {}, ["ok"]] }, keepalive)
    request = Rack::MockRequest.new(middleware)
    keepalive.start

    assert wait_until { pings.size >= 2 }, "expected pings during active window"

    # Let the window expire and confirm keepalive goes silent.
    sleep 0.14
    pings.clear
    sleep 0.08
    assert_equal 0, pings.size

    # A new real request should wake the parked keepalive and resume pinging.
    assert_equal "ok", request.get("/").body
    assert wait_until { pings.size >= 1 }, "expected keepalive to resume after request"
  ensure
    keepalive&.stop
  end

  def test_disabled_when_window_is_zero
    pings = 0
    keepalive = PreviewKeepalive.new(window: 0, interval: 0.01, pinger: -> { pings += 1 })
    keepalive.start
    sleep 0.04
    assert_equal 0, pings
  ensure
    keepalive&.stop
  end

  def test_requests_during_active_window_do_not_trigger_extra_pings
    pings = Queue.new
    keepalive = PreviewKeepalive.new(window: 0.5, interval: 0.2, pinger: -> { pings << true })
    keepalive.start
    10.times { keepalive.touch! }
    sleep 0.08
    assert_equal 0, pings.size
  ensure
    keepalive&.stop
  end

  def test_ping_services_prefers_gate_and_falls_back_to_oauth
    seen = []
    keepalive = PreviewKeepalive.new(
      window: 60,
      gate_host: "preview.test",
      gate_internal_host: "gate.internal",
      oauth_host: "oauth.internal",
      redis_url: nil
    )
    keepalive.define_singleton_method(:ping_postgres) { seen << :postgres }
    keepalive.define_singleton_method(:ping_redis) { seen << :redis }
    keepalive.define_singleton_method(:ping_http) do |host, port, path, headers = {}|
      seen << [host, port, path, headers]
      host == "gate.internal"
    end

    keepalive.send(:ping_services)
    assert_equal [:postgres, :redis, ["gate.internal", 4180, "/oauth2/auth", { "Host" => "preview.test" }]], seen

    seen.clear
    keepalive.define_singleton_method(:ping_http) do |host, port, path, headers = {}|
      seen << [host, port, path, headers]
      false
    end
    keepalive.send(:ping_services)
    assert_equal(
      [
        :postgres,
        :redis,
        ["gate.internal", 4180, "/oauth2/auth", { "Host" => "preview.test" }],
        ["oauth.internal", 4180, "/ping", {}]
      ],
      seen
    )
  end

end

# Run with the same Caddy version as Railway, preferably in an isolated container.
class GateTest < Minitest::Test
  COOKIE = "_oauth2_proxy=test-session"

  def serve(port, &block)
    server = Puma::Server.new(block)
    server.add_tcp_listener("0.0.0.0", port)
    server.run
    @servers << server
  end

  def request(path, cookie: COOKIE, method: "GET", host: "gate.test")
    headers = {
      "Host" => host, "Cookie" => cookie, "X-Auth-Request-User" => "client",
      "X-Forwarded-User" => "client", "Authorization" => "Basic ignored"
    }
    Net::HTTP.new("127.0.0.1", 4005, nil).send_request(method, path, nil, headers)
  end

  def with_gate(environment)
    settings = {
      "PORT" => "4005", "RAILWAY_PUBLIC_DOMAIN" => "gate.test", "RAILWAY_ENVIRONMENT_NAME" => environment,
      "APP_UPSTREAM" => "127.0.0.1:4001", "OAUTH_UPSTREAM" => "127.0.0.1:4006"
    }
    pid = Process.spawn(settings, ENV.fetch("CADDY", "caddy"), "run", "--config", File.join(__dir__, "Caddyfile"), err: File::NULL)
    child = Process.detach(pid)
    100.times do
      raise "Caddy exited during startup" unless child.alive?

      begin
        assert_equal "302", request("/", cookie: "").code
      rescue Errno::ECONNREFUSED
        sleep 0.05
        next
      end
      return yield
    end
    flunk "Caddy did not start"
  ensure
    if child&.alive?
      Process.kill("TERM", pid)
      child.join
    end
  end

  def test_authentication_loading_and_direct_forwarding
    @servers = []
    serve(4006) do |env|
      if env["PATH_INFO"] == "/oauth2/start"
        [200, {}, ["oauth"]]
      elsif env["HTTP_COOKIE"].to_s.include?(COOKIE)
        [202, { "x-auth-request-user" => "member" }, []]
      else
        [401, {}, []]
      end
    end
    with_gate("hcb-pr-1") do
      assert_equal "421", request("/", host: "wrong.test").code
      assert_equal "oauth", request("/oauth2/start", cookie: "").body
      assert_equal "/oauth2/start?rd=%2Fa%3Fone%3D1%26two%3D2", request("/a?one=1&two=2", cookie: "")["Location"]
      assert_equal "404", request("/__dashboard").code
      assert_equal "404", request("/__web_console/repl_sessions").code
      cold = request("/")
      assert_equal "503", cold.code
      assert_equal "no-store", cold["Cache-Control"]
      assert_includes cold.body, 'http-equiv="refresh"'
      post = request("/", method: "POST")
      assert_equal "502", post.code
      refute_includes post.body, 'http-equiv="refresh"'
      serve(4001) do |env|
        next [503, {}, ["application error"]] if env["PATH_INFO"] == "/error"

        keys = %w[HTTP_COOKIE HTTP_X_AUTH_REQUEST_USER HTTP_X_FORWARDED_USER HTTP_AUTHORIZATION HTTP_X_FORWARDED_PROTO]
        [200, {}, [JSON.generate(env.values_at(*keys))]]
      end
      assert_equal "application error", request("/error").body
      normal = request("/", cookie: "a=1; #{COOKIE}; _oauth2_proxy_1=chunk; b=2")
      assert_equal ["a=1; b=2", nil, nil, nil, "https"], JSON.parse(normal.body)
    end
    with_gate("preview-base") do
      assert_equal "302", request("/__dashboard", cookie: "").code
      assert_equal [nil, "member", nil, nil, "https"], JSON.parse(request("/__dashboard").body)
    end
  ensure
    @servers.each { |server| server.stop(true) }
  end

end
