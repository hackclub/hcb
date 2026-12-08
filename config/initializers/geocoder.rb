# frozen_string_literal: true

Geocoder.configure(
  timeout: 15,

  lookup: :mapbox,
  mapbox: { api_key: Credentials.fetch(:MAPBOX, :API_KEY) },

  ip_lookup: :ipinfo_io,
  ipinfo_io: { api_key: Credentials.fetch(:IP_INFO) },

  cache: Redis.new(url: Rails.env.production? ? ENV["REDIS_CACHE_URL"] : ENV["REDIS_URL"]),
  cache_options: {
    # ipinfo.io rate limits at 50,000/month with a free account (about 70
    # requests per hour).
    #
    # The same cache holds the partial street addresses AddressSuggestionService
    # looks up as someone types into an address form. Keeping those for two
    # days is fine: this is HCB's own Redis, and the address a person picks is
    # about to be stored in full on the record the form creates anyway.
    expiration: 2.days,
  }
)
