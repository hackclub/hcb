# frozen_string_literal: true

require "concurrent/promises"
require "erb"
require "json"
require "net/http"
require "rack"
require "time"

# Mounted only on preview-base. The gate sets the username after GitHub sign-in.
# Cache only the rendered table, never the API response or the viewer's name.
class PreviewDashboard
  include ERB::Util

  API = URI("https://backboard.railway.com/graphql/v2")
  TEMPLATE = ERB.new(File.read(File.join(__dir__, "dashboard.html.erb")))
  # vCPU-minute, GB-minute, GB-minute and GB respectively.
  PRICES = { "CPU_USAGE" => 0.000463, "MEMORY_USAGE_GB" => 0.000231, "DISK_USAGE_GB" => 0.000003472222222, "NETWORK_TX_GB" => 0.05 }.freeze
  MEASUREMENTS = "measurements: [#{PRICES.keys.join(', ')}]".freeze

  def initialize(app, token, host)
    @app, @token, @origin = app, token, "https://#{host}"
    @project = ENV["RAILWAY_PROJECT_ID"]
    @base = ENV["RAILWAY_ENVIRONMENT_ID"]
    @repo = "#{ENV['RAILWAY_GIT_REPO_OWNER']}/#{ENV['RAILWAY_GIT_REPO_NAME']}"
    @cache = ActiveSupport::Cache::MemoryStore.new
  end

  def call(env)
    path = env["PATH_INFO"]
    return @app.call(env) unless path == "/__dashboard" || path.start_with?("/__dashboard/")

    user = env["HTTP_X_AUTH_REQUEST_USER"]
    return response(403) if user.to_s.empty?

    request = Rack::Request.new(env)
    if request.get? || request.head?
      case path
      when "/__dashboard"      then response(200, request.head? ? "" : render(user))
      when "/__dashboard/body" then response(200, request.head? ? "" : body)
      else response(404)
      end
    elsif request.post? && path == "/__dashboard/sleep" && !@token.to_s.empty?
      sleep_preview(request)
    else
      response(404)
    end
  end

  private

  def response(status, html = "", headers = {})
    [status, { "content-type" => "text/html; charset=utf-8", "cache-control" => "no-store", "x-frame-options" => "DENY" }.merge(headers), [html]]
  end

  def query(document, variables)
    request = Net::HTTP::Post.new(API)
    request["Authorization"] = "Bearer #{@token}"
    request["Content-Type"] = "application/json"
    request["User-Agent"] = "hcb-preview-dashboard"
    request.body = JSON.generate(query: document, variables: variables)
    result = Net::HTTP.start(API.host, API.port, use_ssl: true, open_timeout: 5, read_timeout: 20) { |http| http.request(request) }
    result.value
    payload = JSON.parse(result.body)
    raise "Railway API error" if payload["errors"]&.any?

    payload.fetch("data")
  end

  def environments
    data = query(<<~GRAPHQL, project: @project)
      query($project: String!) {
        project(id: $project) {
          environments { edges { node {
            id name serviceInstances { edges { node {
              serviceId serviceName domains { serviceDomains { domain } }
              latestDeployment { id status createdAt meta }
            } } }
          } } }
        }
      }
    GRAPHQL
    data.dig("project", "environments", "edges").map do |edge|
      env = edge.fetch("node")
      services = env.fetch("serviceInstances").fetch("edges").map { |s| s.fetch("node") }.index_by { |s| s["serviceName"] }
      deployments = services.transform_values { |s| s["latestDeployment"] }.compact
      {
        id: env["id"], name: env["name"], pr: env["name"][/pr-(\d+)\z/, 1], deployments: deployments,
        awake: deployments.values.select { |dep| dep["status"] == "SUCCESS" },
        host: services.dig("gate", "domains", "serviceDomains", 0, "domain"), oauth: services.dig("oauth", "serviceId")
      }
    end.sort_by { |env| [env[:pr] ? 1 : 0, -env[:pr].to_i] }
  end

  def sleep_preview(request)
    return response(403) unless request.env["HTTP_ORIGIN"] == @origin
    return response(400) unless request.media_type == "application/x-www-form-urlencoded" && request.content_length.to_s.match?(/\A\d{1,4}\z/)

    form = URI.decode_www_form(request.body.read(request.content_length.to_i).to_s)
    field, id = form.first
    return response(400) unless form.one? && field == "env" && !id.empty?

    # Resolve current deployments from this project. Never take deployment IDs from the form.
    env = environments.find { |item| item[:id] == id }
    return response(404) unless env

    env[:awake].each do |deployment|
      query("mutation($id: String!) { deploymentSleep(id: $id) }", id: deployment.fetch("id"))
    end
    @cache.clear
    response(303, "", "location" => "/__dashboard")
  rescue => e
    warn "[dashboard] sleep failed (#{e.class})"
    response(502, "Could not put the preview to sleep. Check its status before trying again.")
  end

  # Fetch independent sections together. Missing billing or log permissions
  # shouldn't hide the list of previews or prevent the dashboard from loading.
  def optional(&block)
    Concurrent::Promises.future do
      block.call
    rescue => e
      warn "[dashboard] section unavailable (#{e.class})"
      nil
    end
  end

  def sign_ins(env)
    logs = query(<<~GRAPHQL, id: env[:id]).fetch("environmentLogs")
      query($id: String!) { environmentLogs(environmentId: $id, filter: "AuthSuccess", beforeLimit: 100) { timestamp message } }
    GRAPHQL
    logs.filter_map do |entry|
      login = entry["message"][/\buser:(\S+)/, 1]
      { login: login, env: env[:name], at: entry["timestamp"] } if login
    end
  end

  def allowed_users(base)
    return [] unless base&.dig(:oauth)

    data = query(<<~GRAPHQL, p: @project, e: @base, s: base[:oauth])
      query($p: String!, $e: String!, $s: String!) { variables(projectId: $p, environmentId: $e, serviceId: $s) }
    GRAPHQL
    data.dig("variables", "OAUTH2_PROXY_GITHUB_USERS").to_s.split(",").map(&:strip).reject(&:empty?).uniq.sort_by(&:downcase)
  end

  def body
    return '<p class="note">Set a sealed <code>RAILWAY_API_TOKEN</code> on the base app to enable the dashboard.</p>' if @token.to_s.empty?

    @cache.fetch("body", expires_in: 15) do
      envs = environments
      month = Time.now.utc.beginning_of_month
      # Railway can deny the usage queries if they are combined in one request.
      usage = optional do
        query(<<~GRAPHQL, p: @project, start: month.iso8601).fetch("usage")
          query($p: String!, $start: DateTime!) {
            usage(projectId: $p, #{MEASUREMENTS}, groupBy: [ENVIRONMENT_ID], startDate: $start, includeDeleted: true) {
              measurement value tags { environmentId }
            }
          }
        GRAPHQL
      end
      estimate = optional do
        query(<<~GRAPHQL, p: @project).fetch("estimatedUsage")
          query($p: String!) { estimatedUsage(projectId: $p, #{MEASUREMENTS}) { measurement estimatedValue } }
        GRAPHQL
      end
      allowed = optional { allowed_users(envs.find { |env| env[:id] == @base }) }
      signins = envs.each_slice(8).flat_map do |batch|
        batch.map { |env| optional { sign_ins(env) } }.flat_map { |job| job.value! || [] }
      end.sort_by { |entry| entry[:at] }.reverse
      render(nil, envs: envs, month: month, usage: usage.value!, estimate: estimate.value!, allowed: allowed.value!, signins: signins)
    end
  rescue => e
    warn "[dashboard] load failed (#{e.class})"
    '<p class="note">Could not reach Railway. The dashboard will retry automatically.</p>'
  end

  def render(user, **data)
    TEMPLATE.result(binding)
  end

  def cost(rows, key = "value")
    return "n/a" unless rows

    format("$%.2f", rows.sum { |row| PRICES.fetch(row["measurement"], 0) * row[key].to_f })
  end

  def ago(timestamp)
    return "" unless timestamp

    elapsed = Time.now - Time.iso8601(timestamp)
    { "d" => 86_400, "h" => 3600, "m" => 60 }.each do |unit, seconds|
      return "#{(elapsed / seconds).floor}#{unit} ago" if elapsed >= seconds
    end
    "just now"
  end

end
