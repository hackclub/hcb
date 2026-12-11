# frozen_string_literal: true

require "capybara/cuprite"

# Capybara pings its local app server before each session
WebMock.disable_net_connect!(allow_localhost: true)

# Skip config/puma.rb, which fetches Doppler secrets when DOPPLER_TOKEN is set
Capybara.server = :puma, { Silent: true, config_files: ["-"] }

LOCAL_URL = /\Ahttp:\/\/127\.0\.0\.1:\d+\//
# <emoji-picker> downloads its emoji list from jsdelivr; ASCII since Ferrum sends character count as content-length
EMOJI_DATA = [{ annotation: "smile", emoji: ":)", group: 0, order: 1, version: 1 }].to_json
EXTERNAL_STUBS = {
  /\Ahttps:\/\/cdn\.jsdelivr\.net\/npm\/emoji-picker-element-data@/ => EMOJI_DATA,
  /\Ahttps:\/\/blog\.hcb\.hackclub\.com\/api\/unreads/              => { count: 0 }.to_json, # sidebar changelog badge
}.freeze
BLOG_EMBED_URL = /\Ahttps:\/\/blog\.hcb\.hackclub\.com\/embed/ # the sidebar's blog widget iframe

# `visit` returns once the page has loaded, while the turbo-frames it fetches
# can still be rendering. Wait for them too, so a spec doesn't act on a page
# that's about to change under it.
module SettledVisit
  def visit(...)
    super
    expect(page).to have_no_css("turbo-frame[busy]", visible: :all)
  end
end

RSpec.configure do |config|
  config.include SettledVisit, type: :system

  # Match production so pages render the CSRF meta tags that fetch() calls read
  config.around(:each, type: :system) do |example|
    ActionController::Base.allow_forgery_protection = true
    example.run
  ensure
    ActionController::Base.allow_forgery_protection = false
  end

  config.before(:each, type: :system) do
    driven_by :cuprite, screen_size: [1400, 1400], options: {
      timeout: 15, # first page render compiles assets, which can exceed the 5s default
      process_timeout: 60, # Chrome can take more than the 10s default to boot on a busy CI runner
      js_errors: true, # fail the spec on any uncaught JS exception
      # The sidebar's blog widget is a lazy iframe, which Chrome doesn't load
      # offscreen. Ferrum then waits for its network to go idle, adding 500ms
      # to every `visit`. Loading it straight away lets the stub below end it.
      browser_options: { "blink-settings" => "lazyLoadEnabled=false" },
    }

    # Block third-party requests (Stripe, CDNs, etc.), answering the ones pages need with stand-ins
    browser = page.driver.browser
    # Match the app's time zone, so the browser's today is the server's (they
    # differ on a US evening, which at month-end puts the calendar a month off)
    browser.page.command("Emulation.setTimezoneOverride", timezoneId: Time.zone.tzinfo.identifier)

    cors_headers = { "Access-Control-Allow-Origin" => page.server.base_url, "Access-Control-Allow-Credentials" => "true" }
    browser.network.intercept
    browser.on(:request) do |request|
      stub = EXTERNAL_STUBS.find { |pattern, _| request.match?(pattern) }&.last

      if request.match?(LOCAL_URL)
        request.continue
      elsif request.match?(BLOG_EMBED_URL)
        request.respond(body: "", responseHeaders: { "Content-Type" => "text/html" })
      elsif stub
        request.respond(body: stub, responseHeaders: { "Content-Type" => "application/json", **cors_headers })
      else
        request.abort
      end
    end

    # Stimulus catches errors thrown by controllers and only logs them, so js_errors misses them
    @console_errors = []
    browser.on("Runtime.consoleAPICalled") do |params|
      @console_errors << params["args"].map { |arg| arg["value"] || arg["description"] }.join(" ") if params["type"] == "error"
    end
  rescue Ferrum::ProcessTimeoutError => e # show Chrome's own output when it fails to launch
    raise e, "#{e.message}\nChrome output:\n#{e.output}"
  end

  config.after(:each, type: :system) do
    expect(@console_errors).to be_empty, "Browser console errors:\n#{@console_errors.join("\n")}"
  end
end
