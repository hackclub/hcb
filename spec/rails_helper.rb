# frozen_string_literal: true

# This file is copied to spec/ when you run 'rails generate rspec:install'
require "spec_helper"
ENV["RAILS_ENV"] ||= "test"
# TwilioController verifies webhook signatures with this, so specs need a known
# auth token.
ENV["TWILIO__AUTH_TOKEN"] ||= "test_twilio_auth_token"
# Set before Rails boots so config/initializers/secure_headers.rb builds the
# same policy on every machine, including fork PRs with no secrets.
ENV["ASSET_HOST"] ||= "https://assets.test.invalid"
ENV["S3__BUCKET"] ||= "test-bucket"
ENV["S3__REGION"] ||= "us-east-1"
require File.expand_path("../config/environment", __dir__)
# PaperTrail helper to make it easier to use PaperTrail in specs
require "paper_trail/frameworks/rspec"
# Prevent database truncation if the environment is production
abort("The Rails environment is running in production mode!") if Rails.env.production?
require "rspec/rails"
# Add additional requires below this line. Rails is not loaded until this point!
require "test_prof/recipes/rspec/let_it_be"

# Records shared with let_it_be are found again in each example, so a change
# one example makes to the Ruby object, or an association it loads, never
# reaches the next.
TestProf::LetItBe.configure do |config|
  config.default_modifiers[:refind] = true
end
Dir[Rails.root.join("spec/support/**/*.rb")].sort.each { |f| require f }

# see https://github.com/public-activity/public_activity#testing
# for context around testing PublicActivity
require "public_activity/testing"
PublicActivity.enabled = false

# Requires supporting ruby files with custom matchers and macros, etc, in
# spec/support/ and its subdirectories. Files matching `spec/**/*_spec.rb` are
# run as spec files by default. This means that files in spec/support that end
# in _spec.rb will both be required and run as specs, causing the specs to be
# run twice. It is recommended that you do not name files matching this glob to
# end with _spec.rb. You can configure this pattern with the --pattern
# option on the command line or in ~/.rspec, .rspec or `.rspec-local`.
#
# The following line is provided for convenience purposes. It has the downside
# of increasing the boot-up time by auto-requiring all files in the support
# directory. Alternatively, in the individual `*_spec.rb` files, manually
# require only the support files necessary.
#
# Dir[Rails.root.join('spec', 'support', '**', '*.rb')].sort.each { |f| require f }

# Checks for pending migrations and applies them before tests are run.
# If you are not using ActiveRecord, you can remove these lines.
begin
  ActiveRecord::Migration.maintain_test_schema!
rescue ActiveRecord::PendingMigrationError => e
  puts e.to_s.strip
  exit 1
end
RSpec.configure do |config|
  config.include ActiveSupport::Testing::TimeHelpers
  config.include ActiveJob::TestHelper

  # Remove this line if you're not using ActiveRecord or ActiveRecord fixtures
  config.fixture_paths = [Rails.root.join("spec/fixtures").to_s]

  # rspec-rails defaults this to the relative "spec/fixtures/files". Chrome
  # needs absolute paths: when a system spec passes a relative file_fixture to
  # attach_file, Chrome kills the tab ("bad IPC message, reason 2") as soon as
  # the page saves its form state, failing the spec at random with
  # Ferrum::TimeoutError.
  config.file_fixture_path = Rails.root.join("spec/fixtures/files").to_s

  # If you're not using ActiveRecord, or you'd prefer not to run each of your
  # examples within a transaction, remove the following line or assign false
  # instead of true.
  config.use_transactional_fixtures = true

  # You can uncomment this line to turn off ActiveRecord support entirely.
  # config.use_active_record = false

  # RSpec Rails can automatically mix in different behaviours to your tests
  # based on their file location, for example enabling you to call `get` and
  # `post` in specs under `spec/controllers`.
  #
  # You can disable this behaviour by removing the line below, and instead
  # explicitly tag your specs with their type, e.g.:
  #
  #     RSpec.describe UsersController, type: :controller do
  #       # ...
  #     end
  #
  # The different available types are documented in the features, such as in
  # https://relishapp.com/rspec/rspec-rails/docs
  config.infer_spec_type_from_file_location!

  # Filter lines from Rails gems in backtraces.
  config.filter_rails_from_backtrace!
  # arbitrary gems may also be filtered via:
  # config.filter_gems_from_backtrace("gem name")

  # The v5 API's helpers, for its own specs (see spec/support/api/v5)
  config.define_derived_metadata(file_path: %r{/spec/(requests/api/v5|api/v5)/}) { |metadata| metadata[:v5] = true }

  # Use a new in memory version of flipper per test (so every flag is disabled)
  # per instructions at https://www.flippercloud.io/docs/testing#starting-fresh
  config.before(:each) do |example|
    # System specs keep Flipper's shared test adapter so the app server thread sees their flags
    next if example.metadata[:type] == :system

    Flipper.instance = Flipper.new(Flipper::Adapters::Memory.new)
    [:api_v5_2026, :mcp_v5_enabled].each { |flag| Flipper.enable(flag) } if example.metadata[:v5]
  end

  # YJIT pays off over a long run (about 1.6% faster across the suite) but
  # slows down a run of a few files, so turn it on only for big runs. Turning
  # it on here rather than at boot keeps boot code out of the JIT.
  config.before(:suite) do
    RubyVM::YJIT.enable if defined?(RubyVM::YJIT.enable) && RSpec.world.example_count >= 1000
  end
end
