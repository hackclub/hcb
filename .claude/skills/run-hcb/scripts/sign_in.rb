# frozen_string_literal: true

# Prints a ready-to-use (URL-escaped) `session_token` cookie value for a
# verified session, so a headless browser can load signed-in pages without the
# emailed login code.
#
#   bin/rails runner .claude/skills/run-hcb/scripts/sign_in.rb [EMAIL]
#
# EMAIL defaults to browser-test@example.com. Throwaway addresses matching
# browser-test*@example.com are created (onboarded + verified) if missing;
# any other email must belong to an existing user, which is used as-is.

require "cgi"

abort "sign_in.rb only runs in development (got #{Rails.env})." unless Rails.env.development?

THROWAWAY_EMAIL = /\Abrowser-test[^@]*@example\.com\z/

email = (ARGV.first.presence || "browser-test@example.com").strip.downcase

user = User.find_by(email:)
if user.nil?
  abort "No user with email #{email}. Only browser-test*@example.com addresses are created automatically." unless email.match?(THROWAWAY_EMAIL)

  user = User.create!(email:, full_name: "Browser Tester", phone_number: "+18005550199")
end

# A verified session requires a verified user, and onboarding redirects need a
# name + phone. Only touch throwaway users; real ones are used as they are.
if email.match?(THROWAWAY_EMAIL)
  user.update_columns(verified: true, full_name: user.full_name.presence || "Browser Tester", phone_number: user.phone_number.presence || "+18005550199")
end

session = User::Session.create!(
  user:,
  verified: true,
  session_token: SecureRandom.urlsafe_base64,
  expiration_at: 1.day.from_now,
)

# Build the cookie exactly like the app does, then URL-escape it: Rack
# unescapes cookie values, so the raw encrypted string (which contains `+`,
# `/` and `=`) would otherwise arrive mangled and look signed out.
request = ActionDispatch::Request.new(Rails.application.env_config.merge("HTTP_HOST" => "localhost", "rack.url_scheme" => "http"))
jar = ActionDispatch::Cookies::CookieJar.build(request, {})
jar.encrypted[:session_token] = session.session_token

puts CGI.escape(jar[:session_token])
