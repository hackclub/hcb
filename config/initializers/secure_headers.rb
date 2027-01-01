# frozen_string_literal: true

# `script-src` carries neither `'unsafe-inline'` nor `'unsafe-eval'`:
#   * The inline bootstrap scripts that remain (Plaid, the
#     console banner) are nonced, and no `on*=` attributes are left.
#   * `'unsafe-eval'` was only there for Alpine.js, which our herb views replaced
#     (see dev-docs/guides/herb_views.md).
#
# Note that a nonce makes browsers ignore `'unsafe-inline'` entirely, so the two
# cannot be mixed as a fallback.
#
# `style-src` still needs `'unsafe-inline'`: inline `style=` attributes are used
# throughout, Stripe Elements and Plaid Link inject their own, and a nonce cannot
# cover a style attribute.
#
# Ships report-only: nothing is blocked until CSP_ENFORCE=true. Once reports are
# quiet, flip the default below rather than relying on the variable forever.
# CSP_REPORTING=off drops the report-uri directive without a deploy.

asset_hosts = Array(ENV["ASSET_HOST"].presence)

# Both endpoint shapes: the SDK uses the global one on us-east-1 (what production
# emits today) and the regional one everywhere else.
s3_bucket = Credentials.fetch(:S3, :BUCKET).presence
s3_region = Credentials.fetch(:S3, :REGION).presence
s3_hosts = [
  ("https://#{s3_bucket}.s3.amazonaws.com" if s3_bucket),
  ("https://#{s3_bucket}.s3.#{s3_region}.amazonaws.com" if s3_bucket && s3_region),
].compact

# The Intercom hosts below are its published list, minus the ones for EU and
# Australian workspaces:
# https://www.intercom.com/help/en/articles/3894-using-intercom-with-content-security-policy
csp = {
  preserve_schemes: true,

  # secure_headers pairs every nonce with `'unsafe-inline'` so CSP1-era browsers
  # still run the scripts. Keeping that would undo the point of this policy;
  # browsers that understand nonces ignore `'unsafe-inline'` anyway.
  disable_nonce_backwards_compatibility: true,

  default_src: ["'self'"],
  base_uri: ["'self'"],
  object_src: ["'none'"],
  form_action: ["'self'"] + %w[https://intercom.help https://api-iam.intercom.io https://*.messenger.intercom-chat.com],
  frame_ancestors: ["'self'"], # donation pages relax this per-action

  # `'wasm-unsafe-eval'` permits WebAssembly compilation and nothing else; it does
  # not bring back `eval` or `new Function`. HCB Wrapped reaches `long` through
  # `fast-shuffle`, which compiles a small module when it is imported.
  script_src: ["'self'", "'wasm-unsafe-eval'"] + %w[
    https://js.stripe.com https://*.js.stripe.com https://m.stripe.network
    https://cdn.plaid.com
    https://docuseal.com https://cdn.docuseal.com
    https://challenges.cloudflare.com
    https://plausible.io
    https://www.youtube.com
    https://widget.intercom.io https://js.intercomcdn.com https://app.intercom.io
    https://unpkg.com
    https://cdnjs.cloudflare.com
    https://cdn.jsdelivr.net
  ] + asset_hosts,

  style_src: ["'self'", "'unsafe-inline'"] + %w[
    https://fonts.googleapis.com
    https://cdnjs.cloudflare.com
    https://cdn.jsdelivr.net
    https://unpkg.com
  ] + asset_hosts,

  font_src: ["'self'", "data:"] + %w[https://fonts.gstatic.com https://assets.hackclub.com https://docuseal.co https://unpkg.com https://js.intercomcdn.com https://fonts.intercomcdn.com] + asset_hosts,

  # Blanket https: — images come from too many CDNs and user uploads to enumerate.
  img_src: ["'self'", "data:", "blob:", "https:"],

  # HCB Wrapped's background music is on the Hack Club CDN, which redirects to its storage host.
  media_src: ["'self'", "https://cdn.hackclub.com", "https://user-cdn.hackclub-assets.com", "https://js.intercomcdn.com", "https://downloads.intercomcdn.com"],

  connect_src: ["'self'"] + %w[
    https://api.stripe.com https://m.stripe.network https://r.stripe.com https://*.js.stripe.com
    https://link.com https://*.link.com
    https://*.plaid.com
    https://docuseal.com https://docuseal.co https://cdn.docuseal.com
    https://appsignal-endpoint.net
    https://challenges.cloudflare.com
    https://blog.hcb.hackclub.com https://icons.hackclub.com https://assets.hackclub.com
    https://*.cloudfront.net
    https://cdn.jsdelivr.net
    https://plausible.io
    https://via.intercom.io https://api.intercom.io https://api-iam.intercom.io https://api-ping.intercom.io
    https://*.intercom-messenger.com wss://*.intercom-messenger.com
    https://*.messenger.intercom-chat.com wss://*.nexus.intercom-chat.com
    https://nexus-websocket-a.intercom.io wss://nexus-websocket-a.intercom.io
    https://nexus-websocket-b.intercom.io wss://nexus-websocket-b.intercom.io
    https://uploads.intercomcdn.com https://uploads.intercomusercontent.com
  ] + asset_hosts + s3_hosts, # s3: ActiveStorage direct uploads PUT to the presigned URL

  frame_src: ["'self'"] + %w[
    https://js.stripe.com https://*.js.stripe.com https://hooks.stripe.com https://checkout.stripe.com
    https://link.com https://*.link.com
    https://cdn.plaid.com https://*.plaid.com
    https://docuseal.com https://docuseal.co https://cdn.docuseal.com
    https://challenges.cloudflare.com
    https://www.youtube.com https://www.youtube-nocookie.com
    https://*.hackclub.com
    https://links.taxbandits.io https://testlinks.taxbandits.io
    https://intercom-sheets.com https://www.intercom-reporting.com https://player.vimeo.com https://fast.wistia.net
  ] + s3_hosts, # s3: receipt preview iframes use a self path that 302s to S3

  worker_src: ["'self'", "blob:"],
}

# Browsers stop sending reports when the directive goes away, so this is the
# no-deploy lever if report volume becomes a problem.
if ENV["CSP_REPORTING"] != "off"
  csp[:report_uri] = [Rails.configuration.constants[:csp_violation_report_path]]
end

if Rails.env.development?
  localhost = %w[http://localhost:* http://127.0.0.1:*]
  csp[:connect_src] += localhost + %w[ws://localhost:* ws://127.0.0.1:*]
  csp[:frame_src]   += localhost
end

enforce = ENV["CSP_ENFORCE"] == "true"

SecureHeaders::Configuration.default do |config|
  # HSTS comes from config.force_ssl; cookie flags are Rails' job.
  config.hsts    = SecureHeaders::OPT_OUT
  config.cookies = SecureHeaders::OPT_OUT

  config.x_frame_options        = "SAMEORIGIN"
  config.x_content_type_options = "nosniff"
  config.referrer_policy        = "strict-origin-when-cross-origin"

  config.csp             = enforce ? csp : SecureHeaders::OPT_OUT
  config.csp_report_only = enforce ? SecureHeaders::OPT_OUT : csp
end
