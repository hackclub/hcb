# frozen_string_literal: true

# Headless-Chrome screenshots of local HCB pages, via Ferrum (already in the
# bundle through cuprite).
#
#   bundle exec ruby .claude/skills/run-hcb/scripts/shoot.rb [options] PATH [PATH ...]
#
#   --cookie VALUE   escaped session_token cookie from sign_in.rb (omit = signed out)
#   --theme NAME     light | dark (default light)
#   --width N        viewport width (default 1280; 390 for a phone)
#   --height N       viewport height (default 1000)
#   --base URL       app URL (default http://localhost:3000)
#   --out DIR        screenshot directory (default tmp/browser-shots)
#
# For each PATH: saves a full-page PNG and prints status, final URL (so a
# bounce to /users/auth is obvious), title, and any JS errors.

require "ferrum"
require "fileutils"
require "optparse"

options = { theme: "light", width: 1280, height: 1000, base: "http://localhost:3000", out: "tmp/browser-shots" }
OptionParser.new do |parser|
  parser.on("--cookie VALUE") { |v| options[:cookie] = v.strip }
  parser.on("--theme NAME", %w[light dark]) { |v| options[:theme] = v }
  parser.on("--width N", Integer) { |v| options[:width] = v }
  parser.on("--height N", Integer) { |v| options[:height] = v }
  parser.on("--base URL") { |v| options[:base] = v.chomp("/") }
  parser.on("--out DIR") { |v| options[:out] = v }
end.parse!

abort "Usage: shoot.rb [options] PATH [PATH ...]" if ARGV.empty?
FileUtils.mkdir_p(options[:out])

host = URI(options[:base]).host
browser = Ferrum::Browser.new(window_size: [options[:width], options[:height]], timeout: 60, process_timeout: 30)
errors = []
# Keep full messages (stack included) so noise filtering can see where they came from.
browser.on("Runtime.exceptionThrown") { |params| errors << params.dig("exceptionDetails", "exception", "description").to_s }
browser.on("Runtime.consoleAPICalled") do |params|
  next unless params["type"] == "error"

  errors << params["args"].map { |arg| arg["value"] || arg["description"] }.join(" ")
end

# The app picks dark mode from the `theme` cookie, not prefers-color-scheme.
browser.cookies.set(name: "theme", value: options[:theme], domain: host, path: "/")
browser.cookies.set(name: "session_token", value: options[:cookie], domain: host, path: "/") if options[:cookie]

# Noise that shows up on every local page; not worth reporting.
KNOWN_NOISE = [/Beacon/i, /helpscout/i, /notification count/i].freeze

begin
  ARGV.each do |path|
    errors.clear
    url = if path.start_with?("http", "file:")
            path
          else
            "#{options[:base]}#{path.start_with?("/") ? path : "/#{path}"}"
          end
    browser.goto(url)
    browser.network.wait_for_idle(timeout: 10) rescue nil
    sleep 0.5

    slug = path.sub(/\A\w+:\/\/[^\/]*/, "").gsub(/[^\w]+/, "_").gsub(/\A_|_\z/, "")
    slug = "root" if slug.empty?
    file = File.join(options[:out], "#{slug}-#{options[:theme]}-#{options[:width]}#{"-signed-out" unless options[:cookie]}.png")
    browser.screenshot(path: file, full: true)

    real_errors = errors.uniq.reject { |error| KNOWN_NOISE.any? { |noise| error.match?(noise) } }.map { |error| error.lines.first.to_s.strip }
    puts path
    puts "  status=#{browser.network.status.inspect} url=#{browser.current_url}"
    puts "  title=#{browser.title.inspect}"
    puts "  screenshot=#{file}"
    puts "  js_errors=#{real_errors.inspect}" if real_errors.any?
    puts "  WARNING: redirected to sign in" if browser.current_url.include?("/users/auth") && !path.include?("/users/auth")
  end
ensure
  browser&.quit
end
