# frozen_string_literal: true

class Rack::Attack
  # Every rule below keys on `req.ip`, so it has to be an address the client
  # can't choose, which ActionDispatch::RemoteIp works out
  class Request < ::Rack::Request
    def ip
      (env["action_dispatch.remote_ip"] || env["REMOTE_ADDR"]).to_s
    end

    # Rails routes a//path, path/ and path.format to the same action, so rules for a
    # specific action have to match on this instead of `path`. The slashes go through
    # the router's own normalizer, so the two can't disagree.
    def normalized_path
      ActionDispatch::Journey::Router::Utils.normalize_path(path).sub(/\.[^.\/]*\z/, "")
    end

    # The params as the controller will see them. `Rack::Request#params` ignores JSON
    # bodies, and prefers the body over the query string where Rails does the opposite.
    def rails_params
      ActionDispatch::Request.new(env).params
    rescue
      # Malformed input. Rails fails on it again before the action runs, so there's
      # nothing to count.
      {}
    end

  end

  ### Configure Cache ###

  # If you don't want to use Rails.cache (Rack::Attack's default), then
  # configure it here.
  #
  # Note: The store is only used for throttling (not blocklisting and
  # safelisting). It must implement .increment and .write like
  # ActiveSupport::Cache::Store

  # Rack::Attack.cache.store = ActiveSupport::Cache::MemoryStore.new

  # Blacklist
  bad_ips = Credentials.fetch("BLOCKED_IPS")&.split(",")&.map(&:strip)
  Rack::Attack.blocklist "Block IPs from Environment Variable" do |req|
    bad_ips&.include?(req.ip)
  end

  # Safelist Hack Club Office(s)
  Credentials.fetch(:OFFICE_IP)&.split(",")&.map(&:strip)&.each do |office_ip|
    safelist_ip(office_ip)
  end
  safelist_ip("10.0.0.0/16")

  # Get the IP addresses of stripe as an array
  stripe_ips_webhooks = File.readlines(Rails.root.join("config/stripe_ips_webhooks.txt")).map(&:strip)
  column_ips_webhooks = File.readlines(Rails.root.join("config/column_ips_webhooks.txt")).map(&:strip)

  # Allow those IP addresses to send us as many webhooks as they like, but block all others
  safelist("always allow Stripe IPs to send webhooks") do |req|
    req.post? && stripe_ips_webhooks.include?(req.ip) && req.path == "/stripe/webhook"
  end

  safelist("always allow Column IPs to send webhooks") do |req|
    req.post? && column_ips_webhooks.include?(req.ip) && req.path == "/webhooks/column"
  end

  blocklist("block Stripe webhooks from non-Stripe IPs") do |req|
    next false unless req.path == "/stripe/webhook"

    !stripe_ips_webhooks.include?(req.ip)
  end

  blocklist("block Column webhooks from non-Column IPs") do |req|
    next false unless req.path == "/webhooks/column"

    !column_ips_webhooks.include?(req.ip)
  end

  ### Throttle Spammy Clients ###

  # If any single client IP is making tons of requests, then they're
  # probably malicious or a poorly-configured scraper. Either way, they
  # don't deserve to hog all of the app server's CPU. Cut them off!
  #
  # Note: If you're serving assets through rack, those requests may be
  # counted by rack-attack and this throttle may be activated too
  # quickly. If so, enable the condition to exclude them from tracking.

  # Must match the csp-reports throttle below exactly, so anything it doesn't
  # cover still falls back to req/ip.
  csp_report_path = Rails.configuration.constants[:csp_violation_report_path]
  csp_report = lambda do |req|
    req.post? && req.normalized_path == csp_report_path
  end

  # Requests to the MCP server (McpController) that carry a token. Assistants
  # like Claude and ChatGPT call from their own servers, so one IP can carry
  # every HCB user of that assistant: these are limited per token ("mcp/token")
  # instead of on the shared per-IP budget.
  mcp_with_token = lambda do |req|
    req.normalized_path == "/mcp" && req.get_header("HTTP_AUTHORIZATION").present?
  end

  # Reject oversized reports here rather than in the controller: Rails buffers
  # the whole body before any controller code runs.
  blocklist("oversized csp reports") do |req|
    csp_report.call(req) && req.content_length.to_i > Rails.configuration.constants[:csp_violation_report_max_bytes]
  end

  posthog_proxy = ->(req) { PosthogService.proxy_path?(req.path) }

  blocklist("oversized posthog proxy payloads") do |req|
    posthog_proxy.call(req) && req.content_length.to_i > Rails.configuration.constants[:posthog_proxy_max_bytes]
  end

  # Throttle all requests by IP (60rpm)
  #
  # Key: "rack::attack:#{Time.now.to_i/:period}:req/ip:#{req.ip}"
  throttle("req/ip", limit: 1000, period: 5.minutes) do |req|
    # Browsers, not users, decide CSP report and PostHog replay volume; throttled separately below.
    req.ip unless req.path.start_with?("/assets") ||
                  req.path.start_with?("/admin") ||
                  req.path.start_with?("/stats") ||
                  csp_report.call(req) ||
                  mcp_with_token.call(req) ||
                  posthog_proxy.call(req)
  end

  # Key: "rack::attack:#{Time.now.to_i/:period}:csp-reports/ip:#{req.ip}"
  throttle("csp-reports/ip", limit: 60, period: 1.minute) do |req|
    req.ip if csp_report.call(req)
  end

  # A fleet-wide ceiling as well as a per-IP one: a policy that starts reporting
  # on every page load is a volume problem no per-IP limit would catch. Set well
  # above plausible real volume, since a shared bucket that abuse can saturate
  # would suppress the reports this rollout depends on.
  throttle("csp-reports/global", limit: 3_000, period: 1.minute) do |req|
    "global" if csp_report.call(req)
  end

  throttle("posthog-proxy/ip", limit: 300, period: 1.minute) do |req|
    req.ip if posthog_proxy.call(req)
  end

  throttle("posthog-proxy/global", limit: 15_000, period: 1.minute) do |req|
    "global" if posthog_proxy.call(req)
  end

  ### Prevent Brute-Force Login Attacks ###

  # The most common brute-force login attack is a brute-force password
  # attack where an attacker simply tries a large number of emails and
  # passwords to see if any credentials match.
  #
  # Another common method of attack is to use a swarm of computers with
  # different IPs to try brute-forcing a password for a specific account.

  # Paths that initiate a Login flow. /logins is the canonical entry point;
  # /first creates a Login on the existing-user branch of the FIRST signup
  # form; /logins/passkey creates a verified Login from a passkey. All share
  # the per-IP throttle. A passkey sign-in sends no email, so the per-email
  # throttle skips it; its failures count towards the fail2ban below instead.
  LOGIN_INITIATION_PATHS = ["/logins", "/logins/passkey", "/first"].freeze

  # Throttle POST requests to login-initiation paths by IP address
  #
  # Key: "rack::attack:#{Time.now.to_i/:period}:logins/ip:#{req.ip}"
  throttle("logins/ip", limit: 5, period: 20.seconds) do |req|
    if LOGIN_INITIATION_PATHS.include?(req.normalized_path) && req.post?
      req.ip
    end
  end

  # Throttle /logins/passkey_options by IP address since each call writes a
  # single-use challenge key to Redis. HEAD runs the action too. Every visit to
  # the sign-in page asks for a challenge, and a classroom shares one IP and
  # arrives all at once, so the limit is counted over five minutes, not one.
  throttle("logins/passkey_options/ip", limit: 300, period: 5.minutes) do |req|
    req.ip if (req.get? || req.head?) && req.normalized_path == "/logins/passkey_options"
  end

  # Throttle POST requests to login-initiation paths by email param
  #
  # Key: "rack::attack:#{Time.now.to_i/:period}:logins/email:#{normalized_email}"
  #
  # Note: This creates a problem where a malicious user could intentionally
  # throttle logins for another user and force their login requests to be
  # denied, but that's not very common and shouldn't happen to you. (Knock
  # on wood!)
  throttle("logins/email", limit: 5, period: 20.seconds) do |req|
    if LOGIN_INITIATION_PATHS.include?(req.normalized_path) && req.post?
      # /logins uses params[:email]; /first uses params[:user][:email].
      params = req.rails_params
      params = params["user"] if req.normalized_path == "/first"
      raw = params["email"] if params.is_a?(Hash)
      raw.to_s.scrub.downcase.gsub(/\s+/, "").presence
    end
  end

  # Throttle POSTs to per-Login factor-trigger endpoints (POST /logins/:id/email
  # and POST /logins/:id/sms). These dispatch real emails / Twilio SMS, so a
  # single Login row can become a bombing channel without rate limits. The
  # first cap is per IP (cross-victim flood); the second is per Login hashid
  # (sustained flood against one victim).
  LOGIN_FACTOR_TRIGGER_PATH = /\A\/logins\/(?<hashid>[^\/]+)\/(?:email|sms)\z/

  # The router decodes percent-encoded ids, so decode them here too. Otherwise each
  # spelling of the same hashid gets its own budget.
  def self.login_hashid(req, pattern)
    hashid = req.normalized_path[pattern, :hashid]
    CGI.unescapeURIComponent(hashid).scrub if hashid
  end

  throttle("logins/factor-trigger/ip", limit: 5, period: 20.seconds) do |req|
    if req.post? && LOGIN_FACTOR_TRIGGER_PATH.match?(req.normalized_path)
      req.ip
    end
  end

  throttle("logins/factor-trigger/login", limit: 3, period: 1.minute) do |req|
    login_hashid(req, LOGIN_FACTOR_TRIGGER_PATH) if req.post?
  end

  # POST /logins/:id/complete is where codes get guessed. The app caps wrong
  # email codes per Login and per user (see ProcessLoginService); these are a
  # cheaper layer in front of that. Legitimate users post here once per factor,
  # plus the odd typo. Passkey sign-in posts to /logins/complete, without an id.
  LOGIN_COMPLETE_PATH = /\A\/logins(?:\/(?<hashid>[^\/]+))?\/complete\z/

  throttle("logins/complete/ip", limit: 20, period: 1.minute) do |req|
    req.ip if req.post? && LOGIN_COMPLETE_PATH.match?(req.normalized_path)
  end

  throttle("logins/complete/login", limit: 10, period: 5.minutes) do |req|
    login_hashid(req, LOGIN_COMPLETE_PATH) if req.post?
  end

  # Only the app knows whether an attempt failed, so LoginsController#complete
  # and #passkey record failures with `Fail2Ban.filter` (LOGIN_COMPLETE_FAIL2BAN)
  # and this rule turns an IP away from both once it's banned. Spraying guesses
  # across many accounts gets past the per-user cap, but not this.
  LOGIN_COMPLETE_FAIL2BAN = { maxretry: 30, findtime: 15.minutes, bantime: 1.hour }.freeze

  def self.login_complete_fail2ban_key(ip)
    "logins/complete/ip:#{ip}"
  end

  blocklist("fail2ban failed login completions") do |req|
    req.post? &&
      (LOGIN_COMPLETE_PATH.match?(req.normalized_path) || req.normalized_path == "/logins/passkey") &&
      Rack::Attack::Fail2Ban.banned?(login_complete_fail2ban_key(req.ip))
  end

  # Throttle POST requests to SMS verification by IP address
  throttle("sms_verify/ip", limit: 5, period: 8.hours) do |req|
    if req.normalized_path == "/users/start_sms_auth_verification" && req.post?
      req.ip
    end
  end

  # Throttle POST /first/request_org_invite to 2 per day per signed-in user.
  # Each request creates an OrganizerPositionInvite::Request and dispatches a
  # notification email to event managers; the in-controller "no pending
  # request" guard only blocks identical re-submits, leaving room for
  # request → manager-denial → request loops to spam managers. Keyed on the
  # encrypted session_token cookie (stable per session) — unauthenticated
  # requests are rejected at the controller and aren't counted.
  throttle("first/request_org_invite/user", limit: 2, period: 1.day) do |req|
    if req.normalized_path == "/first/request_org_invite" && req.post?
      req.cookies["session_token"]
    end
  end

  # Adding or resending an additional receipt email dispatches a verification
  # email to the address the user entered, so cap sends per session and IP.
  RECEIPT_EMAIL_SEND_PATH = /\A\/receipt_emails(?:\/[^\/]+\/resend)?\z/

  throttle("receipt_emails/send/user", limit: 10, period: 1.hour) do |req|
    if req.post? && RECEIPT_EMAIL_SEND_PATH.match?(req.normalized_path)
      req.cookies["session_token"]
    end
  end

  throttle("receipt_emails/send/ip", limit: 20, period: 1.hour) do |req|
    if req.post? && RECEIPT_EMAIL_SEND_PATH.match?(req.normalized_path)
      req.ip
    end
  end

  throttle("receipt_emails/send/email", limit: 5, period: 1.day) do |req|
    if req.post? && req.normalized_path == "/receipt_emails"
      receipt_email = req.rails_params["user_receipt_email"]
      normalized_inquiry_email(receipt_email["email"]) if receipt_email.is_a?(Hash)
    end
  end

  # Inquiry forms on the /for/* marketing pages each send email to an address the
  # visitor typed, so cap them per IP and per recipient.
  MARKETING_INQUIRY_PATH = /\A\/for\/[a-z0-9-]+\/inquiry\z/
  marketing_inquiry = lambda do |req|
    req.post? && MARKETING_INQUIRY_PATH.match?(req.normalized_path)
  end

  def self.normalized_inquiry_email(raw)
    local, domain = raw.to_s.strip.downcase.gsub(/\s+/, "").split("@", 2)
    return nil if local.blank? || domain.blank?

    local = local.split("+", 2).first
    local = local.delete(".") if %w[gmail.com googlemail.com].include?(domain)
    "#{local}@#{domain}"
  end

  throttle("marketing/inquiry/ip", limit: 5, period: 10.minutes) do |req|
    req.ip if marketing_inquiry.call(req)
  end

  throttle("marketing/inquiry/email", limit: 5, period: 1.day) do |req|
    if marketing_inquiry.call(req)
      inquiry = req.params["ai_safety_inquiry"]
      normalized_inquiry_email((inquiry["email"] if inquiry.is_a?(Hash)) || req.params["email"])
    end
  end

  ### MCP server (McpController) ###

  # Per token, so each connected assistant gets its own budget, generous
  # enough for a long run of matching receipts. Keyed on a hash so the token
  # itself never reaches the cache.
  throttle("mcp/token", limit: 300, period: 1.minute) do |req|
    Digest::SHA256.hexdigest(req.get_header("HTTP_AUTHORIZATION")) if mcp_with_token.call(req)
  end

  # A backstop for made-up tokens, which each get a fresh "mcp/token" budget.
  # High, since an assistant's servers send many users' requests from one IP.
  throttle("mcp/ip", limit: 6_000, period: 5.minutes) do |req|
    req.ip if mcp_with_token.call(req)
  end

  ### Custom Throttle Response ###

  # By default, Rack::Attack returns an HTTP 429 for throttled responses,
  # which is just fine.
  #
  # If you want to return 503 so that the attacker might be fooled into
  # believing that they've successfully broken your app (or you just want to
  # customize the response), then uncomment these lines.
  # self.throttled_response = lambda do |env|
  #  [ 503,  # status
  #    {},   # headers
  #    ['']] # body
  # end
  #
  # Throttle POST requests to /donations/start/hq by IP address
  #
  # Key: "rack::attack:#{Time.now.to_i/:period}:logins/ip:#{req.ip}"
  throttle("donations/start/ip", limit: 100, period: 20.seconds) do |req|
    if req.path.start_with?("/donations/start")
      req.ip
    end
  end

  throttle("donations/hq/ip", limit: 100, period: 20.seconds) do |req|
    if req.path.start_with?("/donations/hq")
      req.ip
    end
  end

  # Reading an organization's transactions runs the transaction engines, which
  # cost seconds per request, and a transparent organization can be read without
  # signing in. The page and its Turbo frame are each requested directly, so both
  # need covering.
  ledger_path = %r{
    \A/
    (?!admin/)                    # `req/ip` above exempts /admin
    [^/]+/                        # organization slug
    (transactions_list | transactions | ledger)
    (\.[^/]*)?                    # `(.:format)` reaches the same action
    /?\z
  }x

  # Presence only: the cookie is encrypted, and verifying it would mean a database
  # lookup ahead of Rails. A forged value falls through to the wider throttle
  # below, which is why that one exists.
  #
  # `Rack::Request#cookies` is string-keyed; a symbol reads as nil every time and
  # throttles signed-in organizers too.
  throttle("transparency/ledger/ip", limit: 25, period: 1.minute) do |req|
    req.ip if req.path.match?(ledger_path) && req.cookies["session_token"].nil?
  end

  # Set far above what clicking through pages reaches, so it only catches
  # automation sending an unverified `session_token`.
  throttle("ledger/ip", limit: 100, period: 1.minute) do |req|
    req.ip if req.path.match?(ledger_path)
  end

  # Prevention against too many TaxBandits API calls and abuse
  tax_form_download_path = %r{
    \A/tax_forms/
    (?<hashid>[^/]+)/download
    (?:\.[^/]*)?                  # `(.:format)` reaches the same action
    /?\z
  }x

  throttle("tax_forms/download/ip", limit: 10, period: 1.minute) do |req|
    req.ip if req.get? && req.path.match?(tax_form_download_path)
  end

  throttle("tax_forms/download/form", limit: 5, period: 1.minute) do |req|
    if req.get? && (m = req.path.match(tax_form_download_path))
      m[:hashid]
    end
  end

  # Receipt files sent to upload_receipt's URLs (McpReceiptsController). They
  # usually come from the user's own computer (curl in the assistant's shell)
  # rather than an assistant's shared servers, so a per-IP limit fits.
  throttle("mcp/receipts/ip", limit: 60, period: 10.minutes) do |req|
    req.ip if req.post? && McpReceiptUploadSizeLimit.upload_path?(req.path)
  end

  # Lockout IP addresses that are hammering your donation page.
  # After 5 requests in 30 seconds, block all requests from that IP for 3 hours.
  blocklist("allow2ban donation scrapers") do |req|
    # `filter` returns false value if request is to your donation page (but still
    # increments the count) so request below the limit are not blocked until
    # they hit the limit.  At that point, filter will return true and block.
    Rack::Attack::Allow2Ban.filter(req.ip, maxretry: 100, findtime: 30.seconds, bantime: 3.minutes) do
      # The count for the IP is incremented if the return value is truthy.
      req.path.start_with?("/donations/start", "/donations/hq")
    end
  end

end

# Only enable in production, unless RACK_ATTACK_ENABLED=true is set to try the
# rules out locally (also run `bin/rails dev:cache`, or nothing gets counted).
Rack::Attack.enabled = Rails.env.production? || ENV["RACK_ATTACK_ENABLED"] == "true"
