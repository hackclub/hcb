# frozen_string_literal: true

# Squishling (https://github.com/Coolhand-Labs/squishling) puts an LLM behind a Ruby method. We use it in apprentice
# mode for receipt matching (ReceiptService::Match): the Ruby implementation answers every call and the LLM runs
# alongside it on the same inputs, so the model can be measured before it serves anything.

# Squishling reaches OpenAI through RubyLLM. (ReceiptService::Extract.features, the baseline's own LLM call,
# uses RubyLLM too, with its own settings.)
RubyLLM.configure do |config|
  config.openai_api_key = Credentials.fetch(:OPENAI, :RECEIPT_EXTRACTION)
  config.request_timeout = 60
  config.max_retries = 0
  config.logger = Rails.logger
end

Squishling.configure do |config|
  config.adapter = :ruby_llm

  # The shadow run happens inside the call, once the Ruby result is ready. Every call that shadows is already in a
  # Sidekiq job (Receipt::SuggestPairingsJob, or the routing job that runs ReceiptBinMailbox; a quick-expense upload
  # attaches its receipt to the expense, so it never shadows), so the model's latency lands on the job and never on
  # a web request, and the run keeps Sidekiq's retry and shutdown semantics. It also means the run is recorded
  # before anything is judged against it: an emailed receipt attached automatically is feedback on the run that
  # just finished. Squishling's thread pool would move only the HTTP call off the job (the file is read and scaled
  # before dispatch), hold database connections from threads the pool isn't sized for, and drop runs with a log line.
  config.apprentice_runner = :inline

  config.logger = Rails.logger

  # No outer-loop agent is set: Squishling uses its Coolhand agent on its own once Coolhand is configured with a key
  # (config/initializers/coolhand.rb).
end
