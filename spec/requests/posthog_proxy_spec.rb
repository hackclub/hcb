# frozen_string_literal: true

require "rails_helper"

RSpec.describe "PostHog Reverse Proxy", type: :request do
  let(:proxy_path) { PosthogService.proxy_path }
  let(:api_key) { "phc_test_project_key" }

  before do
    allow(PosthogService).to receive_messages(
      enabled?: true,
      api_key:,
      host: "https://us.i.posthog.com",
      assets_host: "https://us-assets.i.posthog.com",
      ui_host: "https://us.posthog.com"
    )
  end

  it "returns 404 when PostHog is disabled" do
    allow(PosthogService).to receive(:enabled?).and_return(false)

    post "#{proxy_path}/e/", params: "{}", headers: { "Content-Type" => "application/json" }

    expect(response).to have_http_status(:not_found)
  end

  it "proxies ingestion events to the ingestion host and strips sensitive headers" do
    stub = stub_request(:post, "https://us.i.posthog.com/e/?ip=1&ver=1.467.10")
           .with(body: '{"event":"$pageview"}') { |req|
             !req.headers.key?("Cookie") &&
               !req.headers.key?("Authorization") &&
               !req.headers.key?("X-Csrf-Token") &&
               req.headers["Content-Type"] == "application/json"
           }
      .to_return(
        status: 200,
        body: '{"status":1}',
        headers: {
          "Content-Type" => "application/json",
          "Set-Cookie"   => "upstream_cookie=bad; Path=/",
        }
      )

    post "#{proxy_path}/e/?ip=1&ver=1.467.10",
         params: '{"event":"$pageview"}',
         headers: {
           "Content-Type"  => "application/json",
           "Cookie"        => "session_token=super_secret",
           "Authorization" => "Bearer secret",
           "X-CSRF-Token"  => "csrf_secret",
         }

    expect(stub).to have_been_requested
    expect(response).to have_http_status(:ok)
    expect(response.body).to eq('{"status":1}')
    expect(response.media_type).to eq("application/json")
    expect(Array(response.headers["Set-Cookie"]).join("\n")).not_to include("upstream_cookie")
  end

  it "proxies session recording snapshots to /s/ with Content-Encoding preserved" do
    stub = stub_request(:post, "https://us.i.posthog.com/s/?compression=gzip-js")
           .with(headers: { "Content-Encoding" => "gzip" })
           .to_return(status: 200, body: '{"status":1}', headers: { "Content-Type" => "application/json" })

    post "#{proxy_path}/s/?compression=gzip-js",
         params: "compressed-bytes",
         headers: {
           "Content-Type"     => "text/plain",
           "Content-Encoding" => "gzip",
         }

    expect(stub).to have_been_requested
    expect(response).to have_http_status(:ok)
  end

  it "preserves the raw body for application/x-www-form-urlencoded posts" do
    form_body = "data=eyJ0b2tlbiI6InBoY190ZXN0In0%3D"
    stub = stub_request(:post, "https://us.i.posthog.com/flags/?v=2")
           .with(body: form_body, headers: { "Content-Type" => "application/x-www-form-urlencoded" })
           .to_return(status: 200, body: '{"featureFlags":{}}', headers: { "Content-Type" => "application/json" })

    post "#{proxy_path}/flags/?v=2",
         params: form_body,
         headers: { "Content-Type" => "application/x-www-form-urlencoded" }

    expect(stub).to have_been_requested
    expect(response).to have_http_status(:ok)
    expect(response.body).to eq('{"featureFlags":{}}')
  end

  it "proxies static extension scripts to the assets host and preserves cache headers" do
    stub = stub_request(:get, "https://us-assets.i.posthog.com/static/recorder.js?v=1.467.10")
           .to_return(
             status: 200,
             body: "console.log('recorder');",
             headers: {
               "Content-Type"  => "application/javascript; charset=utf-8",
               "Cache-Control" => "public, max-age=31536000",
               "ETag"          => '"abc123"',
             }
           )

    get "#{proxy_path}/static/recorder.js?v=1.467.10"

    expect(stub).to have_been_requested
    expect(response).to have_http_status(:ok)
    expect(response.body).to eq("console.log('recorder');")
    expect(response.headers["Cache-Control"]).to include("public").and include("max-age=31536000")
    expect(response.headers["ETag"]).to eq('"abc123"')
  end

  it "proxies array config only for the configured project API key" do
    stub = stub_request(:get, "https://us-assets.i.posthog.com/array/#{api_key}/config.js")
           .to_return(status: 200, body: "window._POSTHOG_REMOTE_CONFIG={};", headers: { "Content-Type" => "application/javascript" })

    get "#{proxy_path}/array/#{api_key}/config.js"
    expect(stub).to have_been_requested
    expect(response).to have_http_status(:ok)

    get "#{proxy_path}/array/phc_other_project_key/config.js"
    expect(response).to have_http_status(:not_found)
  end

  it "rejects non-allowlisted paths, non-GET asset requests, and _method overrides" do
    get "#{proxy_path}/api/projects"
    expect(response).to have_http_status(:not_found)

    post "#{proxy_path}/static/recorder.js", params: "{}"
    expect(response).to have_http_status(:not_found)

    get "#{proxy_path}/static/../secret"
    expect(response).to have_http_status(:not_found)

    post "#{proxy_path}/static/recorder.js",
         params: "_method=GET",
         headers: { "Content-Type" => "application/x-www-form-urlencoded" }
    expect(response).to have_http_status(:method_not_allowed)

    post "#{proxy_path}/static/recorder.js",
         params: "{}",
         headers: { "X-Http-Method-Override" => "GET" }
    expect(response).to have_http_status(:method_not_allowed)
  end

  it "does not log form-encoded base64 analytics payloads to Rails.logger" do
    canary_payload = {
      token: api_key,
      distinct_id: "usr_log_test",
      person_properties: {
        email: "LOG_CANARY_EMAIL@example.com",
        "$initial_referrer" => "https://hcb.hackclub.com/admin/users?q=LOG_CANARY_QUERY",
      },
    }.to_json
    encoded = Base64.strict_encode64(canary_payload)
    form_body = "data=#{CGI.escape(encoded)}"

    stub_request(:post, "https://us.i.posthog.com/flags/?v=2")
      .to_return(status: 200, body: '{"featureFlags":{}}', headers: { "Content-Type" => "application/json" })

    log_output = StringIO.new
    original_logger = Rails.logger
    Rails.logger = ActiveSupport::Logger.new(log_output)
    begin
      post "#{proxy_path}/flags/?v=2",
           params: form_body,
           headers: { "Content-Type" => "application/x-www-form-urlencoded" }
    ensure
      Rails.logger = original_logger
    end

    expect(response).to have_http_status(:ok)
    expect(log_output.string).not_to include("LOG_CANARY_EMAIL")
    expect(log_output.string).not_to include("LOG_CANARY_QUERY")
    expect(log_output.string).not_to include(encoded)
  end

  it "sanitizes unexpected HTML response Content-Types to prevent same-origin XSS" do
    stub_request(:get, "https://us-assets.i.posthog.com/static/recorder.js")
      .to_return(status: 502, body: "<html><script>alert(1)</script></html>", headers: { "Content-Type" => "text/html" })

    get "#{proxy_path}/static/recorder.js"

    expect(response).to have_http_status(:bad_gateway)
    expect(response.media_type).to eq("application/octet-stream")
  end

  it "returns 413 before Rack::MethodOverride when payload exceeds MAX_BODY_BYTES" do
    middleware_names = Rails.application.middleware.map(&:name)
    expect(middleware_names.index("PosthogProxySizeLimit"))
      .to be < middleware_names.index("Rack::MethodOverride")

    oversized = "data=#{"a" * (PosthogProxyEndpoint::MAX_BODY_BYTES + 1)}"

    post "#{proxy_path}/s/",
         params: oversized,
         headers: { "Content-Type" => "application/x-www-form-urlencoded" }

    expect(response).to have_http_status(:content_too_large)
  end

  it "returns 502 when upstream times out" do
    stub_request(:post, "https://us.i.posthog.com/e/").to_timeout

    post "#{proxy_path}/e/", params: "{}", headers: { "Content-Type" => "application/json" }

    expect(response).to have_http_status(:bad_gateway)
  end
end
