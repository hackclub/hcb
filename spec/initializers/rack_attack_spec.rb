# frozen_string_literal: true

require "rails_helper"

RSpec.describe Rack::Attack, type: :request do
  # Rack::Attack is only enabled in production, and the test cache is a
  # null_store, which would silently never increment a counter.
  around do |example|
    enabled = Rack::Attack.enabled
    store = Rack::Attack.cache.store
    Rack::Attack.enabled = true
    Rack::Attack.cache.store = ActiveSupport::Cache::MemoryStore.new

    begin
      example.run
    ensure
      Rack::Attack.enabled = enabled
      Rack::Attack.cache.store = store
    end
  end

  def request_for(path, method: "GET", session_token: nil, content_length: nil, params: nil, authorization: nil)
    env = Rack::MockRequest.env_for(path, method:, params:, "REMOTE_ADDR" => "203.0.113.7")
    env["HTTP_AUTHORIZATION"] = authorization if authorization
    env["HTTP_COOKIE"] = "session_token=#{session_token}" if session_token
    env["CONTENT_LENGTH"] = content_length.to_s if content_length
    Rack::Attack::Request.new(env)
  end

  def discriminator(throttle, path, **)
    Rack::Attack.throttles.fetch(throttle).block.call(request_for(path, **))
  end

  def blocklisted?(blocklist, path, **)
    !!Rack::Attack.blocklists.fetch(blocklist).block.call(request_for(path, **))
  end

  describe "Request#ip" do
    it "ignores a client-sent Forwarded header" do
      request = request_for("/logins")
      request.env["REMOTE_ADDR"] = "127.0.0.1"
      request.env["HTTP_FORWARDED"] = "for=198.51.100.1"

      expect(request.ip).to eq("127.0.0.1")
      expect(::Rack::Request.new(request.env).ip).to eq("127.0.0.1")
      expect(ActionDispatch::Request.new(request.env).remote_ip).to eq("127.0.0.1")
    end

    it "uses the address ActionDispatch::RemoteIp worked out" do
      request = request_for("/logins")
      request.env["action_dispatch.remote_ip"] = "198.51.100.2"

      expect(request.ip).to eq("198.51.100.2")
    end

    it "still reads X-Forwarded-For from our proxies" do
      env = Rack::MockRequest.env_for("/logins", "REMOTE_ADDR" => "10.0.0.5", "HTTP_X_FORWARDED_FOR" => "198.51.100.4")

      expect(ActionDispatch::Request.new(env).remote_ip).to eq("198.51.100.4")
    end

    it "can't be spoofed into a safelist through a real request" do
      office_ip = "198.51.100.3"
      Rack::Attack.safelist("spec office") { |req| req.ip == office_ip }

      post "/logins/abc123/complete", headers: { "Forwarded" => "for=#{office_ip}" }

      expect(request.env["rack.attack.matched"]).not_to eq("spec office")
    ensure
      Rack::Attack.safelists.delete("spec office")
    end
  end

  describe "marketing/inquiry" do
    it "throttles both inquiry forms by IP, however the path is spelled" do
      ["/for/ai-safety/inquiry", "/for/ai-safety/inquiry.html", "/for/ai-safety/inquiry/", "/for/funders/inquiry"].each do |path|
        expect(discriminator("marketing/inquiry/ip", path, method: "POST")).to eq("203.0.113.7"), path
        expect(discriminator("marketing/inquiry/email", path, method: "POST", params: { "email" => "a@b.co" })).to eq("a@b.co"), path
      end
    end

    # MockRequest.env_for reads "//x" as protocol-relative, so set the path Rack would see.
    it "covers a doubled leading slash" do
      request = request_for("/for/funders/inquiry", method: "POST")
      request.env["PATH_INFO"] = "//for/funders/inquiry"

      expect(Rack::Attack.throttles.fetch("marketing/inquiry/ip").block.call(request)).to eq("203.0.113.7")
    end

    it "keys the email throttle on the normalized recipient" do
      nested = discriminator("marketing/inquiry/email", "/for/ai-safety/inquiry", method: "POST",
                                                                                  params: { "ai_safety_inquiry" => { "email" => "A.B+x@GMail.com" } })

      expect(nested).to eq("ab@gmail.com")
      expect(described_class.normalized_inquiry_email("ab@gmail.com")).to eq(nested)
    end

    it "ignores GETs and the pages themselves" do
      expect(discriminator("marketing/inquiry/ip", "/for/ai-safety/inquiry")).to be_nil
      expect(discriminator("marketing/inquiry/ip", "/for/funders", method: "POST")).to be_nil
    end
  end

  describe "logins/complete" do
    it "throttles completions by IP and by Login" do
      expect(discriminator("logins/complete/ip", "/logins/abc123/complete", method: "POST")).to eq("203.0.113.7")
      expect(discriminator("logins/complete/login", "/logins/abc123/complete", method: "POST")).to eq("abc123")
    end

    it "ignores other login paths" do
      ["/logins", "/logins/abc123/email", "/logins/abc123/complete/extra"].each do |path|
        expect(discriminator("logins/complete/ip", path, method: "POST")).to be_nil, "expected #{path} not to be throttled"
        expect(discriminator("logins/complete/login", path, method: "POST")).to be_nil, "expected #{path} not to be throttled"
      end
    end

    it "blocks an IP once it has failed too many completions" do
      key = Rack::Attack.login_complete_fail2ban_key("203.0.113.7")
      options = Rack::Attack::LOGIN_COMPLETE_FAIL2BAN

      (options[:maxretry] - 1).times { Rack::Attack::Fail2Ban.filter(key, options) { true } }
      expect(blocklisted?("fail2ban failed login completions", "/logins/abc123/complete", method: "POST")).to be false

      Rack::Attack::Fail2Ban.filter(key, options) { true }
      expect(blocklisted?("fail2ban failed login completions", "/logins/abc123/complete", method: "POST")).to be true
      expect(blocklisted?("fail2ban failed login completions", "/logins/passkey", method: "POST")).to be true
      expect(blocklisted?("fail2ban failed login completions", "/logins", method: "POST")).to be false
      expect(blocklisted?("fail2ban failed login completions", "/logins/passkey_options")).to be false
    end
  end

  describe "login path variants" do
    def expect_routed_to(path, controller, action)
      expect(Rails.application.routes.recognize_path(path, method: "POST")).to include(controller:, action:)
    end

    {
      "/logins"                            => ["logins", "create", "logins/ip"],
      "/logins/passkey"                    => ["logins", "passkey", "logins/ip"],
      "/first"                             => ["users/first", "create", "logins/ip"],
      "/logins/abc123/email"               => ["logins", "email", "logins/factor-trigger/ip"],
      "/logins/abc123/sms"                 => ["logins", "sms", "logins/factor-trigger/ip"],
      "/logins/abc123/complete"            => ["logins", "complete", "logins/complete/ip"],
      "/logins/complete"                   => ["logins", "complete", "logins/complete/ip"],
      "/users/start_sms_auth_verification" => ["users", "start_sms_auth_verification", "sms_verify/ip"],
    }.each do |path, (controller, action, throttle)|
      it "applies #{throttle} to every spelling of #{path}" do
        doubled = path.gsub("/", "//").delete_prefix("/")
        [path, "#{path}/", "#{path}.json", "#{path}.json/", "#{path}.anything", doubled, "#{doubled}.json//"].each do |variant|
          expect_routed_to(variant, controller, action)
          expect(discriminator(throttle, variant, method: "POST")).to eq("203.0.113.7"), variant
        end
      end
    end

    it "covers organization invite requests with a format" do
      expect(discriminator("first/request_org_invite/user", "/first/request_org_invite.json", method: "POST", session_token: "abc")).to eq("abc")
    end

    it "keys the per-Login throttles on the decoded id" do
      ["abc123", "%61bc123", "a%62c%31%32%33"].each do |id|
        expect(discriminator("logins/complete/login", "/logins/#{id}/complete.json", method: "POST")).to eq("abc123"), id
        expect(discriminator("logins/factor-trigger/login", "/logins/#{id}/sms.json", method: "POST")).to eq("abc123"), id
        expect(discriminator("logins/factor-trigger/login", "/logins/#{id}/email", method: "POST")).to eq("abc123"), id
      end
    end

    it "gives /logins/complete no per-Login budget, since it takes no id" do
      expect(discriminator("logins/complete/login", "/logins/complete?id=abc123", method: "POST")).to be_nil
    end

    it "enforces the fail2ban ban on every completion path" do
      options = Rack::Attack::LOGIN_COMPLETE_FAIL2BAN
      options[:maxretry].times { Rack::Attack::Fail2Ban.filter(Rack::Attack.login_complete_fail2ban_key("203.0.113.7"), options) { true } }

      ["/logins/abc123/complete.json", "/logins/complete", "/logins/complete.json", "/logins/passkey", "/logins/passkey.json"].each do |path|
        expect(blocklisted?("fail2ban failed login completions", path, method: "POST")).to be(true), path
      end
    end

    # The router only decodes ids, and is case-sensitive, so these never reach the action.
    it "doesn't need to cover encoded or uppercase path names" do
      ["/%6Cogins", "/LOGINS", "/logins%2Ejson", "/logins/abc123/%63omplete", "/logins/abc123/complete%2Ejson"].each do |path|
        route = begin
          Rails.application.routes.recognize_path(path, method: "POST")
        rescue ActionController::RoutingError
          {}
        end

        expect(route[:controller]).not_to eq("logins"), path
      end
    end

    # Rails answers HEAD by running the GET action, so it stores a challenge too.
    it "throttles GET and HEAD /logins/passkey_options and its path variants" do
      ["/logins/passkey_options", "/logins/passkey_options/", "/logins/passkey_options.json", "/logins//passkey_options"].each do |variant|
        expect(discriminator("logins/passkey_options/ip", variant, method: "GET")).to eq("203.0.113.7"), variant
        expect(discriminator("logins/passkey_options/ip", variant, method: "HEAD")).to eq("203.0.113.7"), variant
      end
      expect(discriminator("logins/passkey_options/ip", "/logins/passkey_options", method: "POST")).to be_nil
    end

    # Every visit to the sign-in page asks for a challenge, and a classroom
    # shares one IP and opens the page together.
    it "lets a classroom open the sign-in page together" do
      40.times { get "/logins/passkey_options", headers: { "REMOTE_ADDR" => "203.0.113.7" } }

      expect(response).to have_http_status(:ok)
    end

    it "ignores GETs of the login pages" do
      expect(discriminator("logins/ip", "/first.json")).to be_nil
      expect(discriminator("logins/complete/login", "/logins/abc123/complete")).to be_nil
    end

    it "doesn't raise on a malformed id" do
      ["%", "%zz", "%FF", "%00", "\xFF".b].each do |id|
        request = request_for("/logins/x/complete", method: "POST")
        request.env["PATH_INFO"] = "/logins/#{id}/complete".b

        expect { Rack::Attack.configuration.throttled?(request) }.not_to raise_error
      end
    end

    it "counts doubled slashes towards the same limit" do
      limit = Rack::Attack.throttles.fetch("logins/complete/login").limit

      freeze_time do
        limit.times { post "/logins//abc123/complete" }
        expect(response).not_to have_http_status(:too_many_requests)

        post "/logins/abc123//complete"
        expect(response).to have_http_status(:too_many_requests)
      end
    end

    it "responds with 429 to repeated completions sent as .json" do
      limit = Rack::Attack.throttles.fetch("logins/complete/login").limit

      freeze_time do
        limit.times { post "/logins/abc123/complete.json" }
        expect(response).not_to have_http_status(:too_many_requests)

        post "/logins/abc123/complete.json"
        expect(response).to have_http_status(:too_many_requests)
      end
    end
  end

  describe "logins/email" do
    def email_key(path, body: nil, content_type: "application/x-www-form-urlencoded")
      env = Rack::MockRequest.env_for(path, method: "POST", input: body.to_s, "CONTENT_TYPE" => content_type)
      Rack::Attack.throttles.fetch("logins/email").block.call(Rack::Attack::Request.new(env))
    end

    it "normalizes the address from a form" do
      expect(email_key("/logins", body: "email=+A%40b.co+")).to eq("a@b.co")
      expect(email_key("/logins.json", body: "email=a%40b.co")).to eq("a@b.co")
      expect(email_key("/first", body: "user[email]=A%40b.co")).to eq("a@b.co")
    end

    it "reads JSON bodies" do
      expect(email_key("/logins", body: { email: "a@b.co" }.to_json, content_type: "application/json")).to eq("a@b.co")
      expect(email_key("/first", body: { user: { email: "a@b.co" } }.to_json, content_type: "application/json")).to eq("a@b.co")
    end

    it "prefers the query string over the body, like Rails" do
      expect(email_key("/logins?email=a%40b.co", body: "email=decoy%40b.co")).to eq("a@b.co")
    end

    it "only reads the param each action uses" do
      expect(email_key("/first", body: "email=decoy%40b.co&user[email]=a%40b.co")).to eq("a@b.co")
      expect(email_key("/first", body: "email=&user[email]=a%40b.co")).to eq("a@b.co")
      expect(email_key("/logins", body: "user[email]=decoy%40b.co")).to be_nil
    end

    it "doesn't raise on unexpected input" do
      [
        ["email[]=a", nil],
        ["email[a]=b", nil],
        ["email=%FF", nil],
        ["email=%", nil],
        ["email=a&email[b]=c", nil],
        ["user=a", nil],
        ["user[]=a", nil],
        ["user[email][]=a", nil],
        ["{", "application/json"],
        ["[1]", "application/json"],
        ["null", "application/json"],
        ['{"user":[1],"email":{"a":1}}', "application/json"],
        ["\xFF".b, "application/json"],
        ["x", "multipart/form-data; boundary=y"],
      ].each do |body, content_type|
        ["/logins", "/first"].each do |path|
          expect { email_key(path, body:, **{ content_type: }.compact) }.not_to raise_error, "#{path} #{body.inspect}"
        end
      end
      expect { email_key("/logins?email=%FF&a=%") }.not_to raise_error
    end

    it "leaves the body readable for the controller" do
      email = "json-#{SecureRandom.hex(4)}@example.invalid"

      expect {
        post "/logins", params: { email:, login: { return_to: "/" } }, as: :json
      }.to change { User.where(email:).count }.by(1)
    end
  end

  describe "transparency/ledger/ip" do
    it "throttles anonymous reads of any organization's transactions" do
      [
        "/an-organization/transactions",
        "/an-organization/transactions_list",
        "/an-organization/ledger",
        "/some-other-org/transactions_list",
        # The format suffix reaches the same action at the same cost.
        "/an-organization/transactions_list.json",
        "/an-organization/transactions.csv"
      ].each do |path|
        expect(discriminator("transparency/ledger/ip", path)).to eq("203.0.113.7"), "expected #{path} to be throttled"
      end
    end

    it "ignores requests that carry a session_token cookie" do
      expect(discriminator("transparency/ledger/ip", "/an-organization/transactions_list", session_token: "abc123")).to be_nil
    end

    it "ignores paths outside the ledger surface" do
      [
        "/an-organization",
        "/an-organization/team",
        "/an-organization/transactions_list/extra",
        "/admin/ledger",
        "/admin/ledger_items",
        "/storage/representations/redirect/abc/def"
      ].each do |path|
        expect(discriminator("transparency/ledger/ip", path)).to be_nil, "expected #{path} not to be throttled"
      end
    end

    it "responds with 429 once an anonymous client passes the limit" do
      limit = Rack::Attack.throttles.fetch("transparency/ledger/ip").limit

      # Counters bucket by `Time.now.to_i / period`, so a minute boundary
      # mid-loop would reset the count and lose the throttle.
      freeze_time do
        limit.times { get "/an-organization/transactions_list" }
        expect(response.body).not_to eq("Retry later\n")

        get "/an-organization/transactions_list"
        expect(response).to have_http_status(:too_many_requests)
        expect(response.body).to eq("Retry later\n")
      end
    end
  end

  describe "ledger/ip" do
    # A forged `session_token` escapes the throttle above, since the cookie can't
    # be verified at this layer. This is what stops that meaning unlimited access.
    it "applies whether or not a session_token cookie is present" do
      expect(discriminator("ledger/ip", "/an-organization/transactions_list")).to eq("203.0.113.7")
      expect(discriminator("ledger/ip", "/an-organization/transactions_list", session_token: "forged")).to eq("203.0.113.7")
    end

    it "responds with 429 to a client sending an unverified session_token" do
      limit = Rack::Attack.throttles.fetch("ledger/ip").limit
      forged = { "HTTP_COOKIE" => "session_token=forged" }

      freeze_time do
        limit.times { get "/an-organization/transactions_list", headers: forged }
        expect(response.body).not_to eq("Retry later\n")

        get "/an-organization/transactions_list", headers: forged
        expect(response).to have_http_status(:too_many_requests)
      end
    end
  end

  describe "address_suggestions/user" do
    it "throttles lookups by session" do
      ["/address_suggestions", "/address_suggestions.json", "/address_suggestions/"].each do |path|
        expect(discriminator("address_suggestions/user", path, session_token: "abc123")).to eq("abc123"), "expected #{path} to be throttled"
      end
    end

    it "leaves signed-out requests to the shared budget" do
      expect(discriminator("address_suggestions/user", "/address_suggestions")).to be_nil
      expect(discriminator("req/ip", "/address_suggestions")).to eq("203.0.113.7")
    end

    it "ignores other paths and methods" do
      expect(discriminator("address_suggestions/user", "/address_suggestions/extra", session_token: "abc123")).to be_nil
      expect(discriminator("address_suggestions/user", "/address_suggestions", method: "POST", session_token: "abc123")).to be_nil
    end

    it "responds with 429 once a session passes the limit" do
      limit = Rack::Attack.throttles.fetch("address_suggestions/user").limit
      headers = { "HTTP_COOKIE" => "session_token=abc123" }

      freeze_time do
        limit.times { get "/address_suggestions", params: { q: "1 Letterman" }, headers: headers }
        expect(response).not_to have_http_status(:too_many_requests)

        get "/address_suggestions", params: { q: "1 Letterman" }, headers: headers
        expect(response).to have_http_status(:too_many_requests)
      end
    end
  end

  describe "csp-reports/ip" do
    let(:path) { Rails.configuration.constants[:csp_violation_report_path] }

    it "gives reports their own budget instead of the shared one" do
      expect(discriminator("req/ip", path, method: "POST")).to be_nil
      expect(discriminator("csp-reports/ip", path, method: "POST")).to eq("203.0.113.7")
    end

    it "covers the path variants that also route to the controller" do
      ["#{path}/", "#{path}.json"].each do |variant|
        expect(discriminator("csp-reports/ip", variant, method: "POST")).to eq("203.0.113.7"), "expected #{variant} to be throttled"
      end
    end

    # Rails routes a doubled slash to the same action. MockRequest.env_for reads
    # "//x" as protocol-relative, so set the path Rack would actually see.
    it "covers a doubled leading slash" do
      request = request_for(path, method: "POST")
      request.env["PATH_INFO"] = "/#{path}"

      expect(Rack::Attack.throttles.fetch("csp-reports/ip").block.call(request)).to eq("203.0.113.7")
    end

    # GET on this path falls through to events#show, so it has to stay on the
    # shared budget or it would be the one unthrottled path in the app.
    it "leaves non-POST requests to the path on the shared budget" do
      expect(discriminator("req/ip", path)).to eq("203.0.113.7")
      expect(discriminator("csp-reports/ip", path)).to be_nil
    end
  end

  describe "oversized csp reports" do
    let(:path) { Rails.configuration.constants[:csp_violation_report_path] }
    let(:cap) { Rails.configuration.constants[:csp_violation_report_max_bytes] }

    it "rejects a body over the cap before Rails buffers it" do
      expect(blocklisted?("oversized csp reports", path, method: "POST", content_length: cap + 1)).to be true
    end

    it "lets a normal report through" do
      expect(blocklisted?("oversized csp reports", path, method: "POST", content_length: cap)).to be false
    end

    it "ignores other paths" do
      expect(blocklisted?("oversized csp reports", "/branding", method: "POST", content_length: cap + 1)).to be false
    end

    it "is not bypassed by a doubled slash" do
      request = request_for(path, method: "POST", content_length: cap + 1)
      request.env["PATH_INFO"] = "/#{path}"

      expect(Rack::Attack.blocklists.fetch("oversized csp reports").block.call(request)).to be_truthy
    end
  end

  describe "mcp" do
    let(:authorization) { "Bearer hcb_mcp_token" }

    it "limits MCP requests per token instead of on the shared per-IP budget" do
      expect(discriminator("mcp/token", "/mcp", method: "POST", authorization:)).to eq(Digest::SHA256.hexdigest(authorization))
      expect(discriminator("mcp/ip", "/mcp", method: "POST", authorization:)).to eq("203.0.113.7")
      expect(discriminator("req/ip", "/mcp", method: "POST", authorization:)).to be_nil
    end

    it "gives each token its own budget" do
      expect(discriminator("mcp/token", "/mcp", method: "POST", authorization: "Bearer one"))
        .not_to eq(discriminator("mcp/token", "/mcp", method: "POST", authorization: "Bearer two"))
    end

    it "covers the path variants that also route to the controller" do
      ["/mcp/", "/mcp.json", "//mcp"].each do |path|
        request = request_for("/mcp", method: "POST", authorization:)
        request.env["PATH_INFO"] = path

        expect(Rack::Attack.throttles.fetch("mcp/token").block.call(request)).to be_present, path
      end
    end

    it "leaves requests without a token on the shared per-IP budget" do
      expect(discriminator("mcp/token", "/mcp", method: "POST")).to be_nil
      expect(discriminator("mcp/ip", "/mcp", method: "POST")).to be_nil
      expect(discriminator("req/ip", "/mcp", method: "POST")).to eq("203.0.113.7")
    end

    it "ignores tokens sent to other paths" do
      expect(discriminator("mcp/token", "/api/v4/user", authorization:)).to be_nil
      expect(discriminator("req/ip", "/api/v4/user", authorization:)).to eq("203.0.113.7")
    end

    it "responds with 429 once a token passes its limit" do
      limit = Rack::Attack.throttles.fetch("mcp/token").limit
      headers = { "Authorization" => authorization, "Content-Type" => "application/json" }

      freeze_time do
        limit.times { post "/mcp", headers: }
        expect(response).to have_http_status(:unauthorized)

        post "/mcp", headers: headers
        expect(response).to have_http_status(:too_many_requests)

        post "/mcp", headers: headers.merge("Authorization" => "Bearer another_token")
        expect(response).to have_http_status(:unauthorized)
      end
    end
  end

  describe "mcp/receipts/ip" do
    it "throttles uploads to receipt upload URLs by IP, however the path is spelled" do
      ["/mcp/receipts", "//mcp/receipts", "/mcp/receipts/", "/mcp//receipts"].each do |path|
        # Set directly: env_for would read a leading // as a host.
        request = request_for("/mcp/receipts?token=abc", method: "POST")
        request.env["PATH_INFO"] = path

        expect(Rack::Attack.throttles.fetch("mcp/receipts/ip").block.call(request)).to eq("203.0.113.7"), path
      end
    end

    it "ignores the MCP server itself" do
      expect(discriminator("mcp/receipts/ip", "/mcp", method: "POST")).to be_nil
    end
  end

  describe "posthog-proxy" do
    let(:path) { Rails.configuration.constants[:posthog_proxy_path] }
    let(:cap) { Rails.configuration.constants[:posthog_proxy_max_bytes] }

    it "gives proxy traffic its own budget instead of the shared req/ip budget" do
      expect(discriminator("req/ip", "#{path}/e/", method: "POST")).to be_nil
      expect(discriminator("posthog-proxy/ip", "#{path}/e/", method: "POST")).to eq("203.0.113.7")
      expect(discriminator("posthog-proxy/global", "#{path}/e/", method: "POST")).to eq("global")
    end

    it "does not match unrelated paths sharing a prefix" do
      expect(discriminator("req/ip", "#{path}ion")).to eq("203.0.113.7")
      expect(discriminator("posthog-proxy/ip", "#{path}ion")).to be_nil
    end

    it "rejects payloads over the cap before Rails buffers them" do
      expect(blocklisted?("oversized posthog proxy payloads", "#{path}/s/", method: "POST", content_length: cap + 1)).to be true
      expect(blocklisted?("oversized posthog proxy payloads", "#{path}/s/", method: "POST", content_length: cap)).to be false
    end
  end
end
