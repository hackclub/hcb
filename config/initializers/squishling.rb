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

class ReceiptMatchingCoolhandAgent < Squishling::OuterLoopAgents::Coolhand
  def apprentice(review)
    return unless self.class.available?
    return if review.label == "ReceiptService::Match#call" && !ReceiptService::MatchLog.comparable_request?(review.call_id, review.request_id)

    super
  end

  def invalid_output(rejection)
    return unless self.class.available?
    return if rejection.label == "ReceiptService::Match#call" && ReceiptService::MatchLog.reversed_match_request?(rejection.call_id)

    super
  end

end

Squishling.configure do |config|
  config.adapter = :ruby_llm

  # The file read, model call and synchronous Coolhand feedback (including up to five seconds waiting for its
  # request log) stay inside Receipt::ShadowMatchJob, away from the receipt bin and mailbox response.
  config.apprentice_runner = :inline

  config.logger = Rails.logger

  config.outer_loop_agent = ReceiptMatchingCoolhandAgent.new
end
