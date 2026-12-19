# frozen_string_literal: true

namespace :dev do
  desc "Seed a local Hack Club HQ ledger from the public v3 transparency API"
  task seed_hq: :environment do
    abort "dev:seed_hq can only run in development" unless Rails.env.development?

    limit = ENV["HQ_TRANSACTION_LIMIT"]&.then { |value| Integer(value, 10) }
    HQTransparencySeed.new(limit:).run
  end
end
