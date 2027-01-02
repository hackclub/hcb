# frozen_string_literal: true

# discordrb makes its API calls with RestClient and has no way to set a timeout,
# so they'd wait Net::HTTP's 60 seconds (see config/initializers/faraday.rb).
# Net::HTTP also retries a GET once after a read timeout, so that one counts twice.
RestClient::Request.prepend(Module.new do
  def initialize(args)
    super({ open_timeout: 5, timeout: 10 }.merge(args))
  end
end)
