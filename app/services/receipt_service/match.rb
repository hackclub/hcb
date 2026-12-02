# frozen_string_literal: true

module ReceiptService
  # Which of a user's card charges that are missing a receipt does a receipt belong to?
  #
  # This is a Squishling class in apprentice mode (https://github.com/Coolhand-Labs/squishling): the Ruby
  # implementation below is the matching the receipt bin has always done (OCR text, read into features by an LLM,
  # scored against each candidate), and it answers every call. When `apprentice_mode: { when: }` allows it, a model
  # reads the receipt's file alongside it, on the same candidates. The two answers are compared and reported to
  # Coolhand, so the model can be measured against this code before it serves anything.
  # See dev-docs/guides/receipt_matching.md.
  #
  # The model gets the receipt's file and the candidates (listed in its prompt), and nothing the OCR or the
  # extraction produced, and none of this class's code, so the two paths are independent readings of the same
  # receipt. The Ruby path reads what ReceiptService::Extract saved on the receipt, which is held on the instance and
  # never sent.
  class Match
    include Squishling

    # What the model is asked to do. A block, so it's built on each call, once the constants below exist.
    purpose do
      <<~PURPOSE
        A user uploaded the attached receipt (an image of a receipt, invoice, or order confirmation) to their receipt
        bin. Decide which of the candidate card transactions it belongs to, or that it belongs to none of them.

        Read these from the receipt, and compare them with each candidate:

        #{MATCHING_FEATURES.map { |name| "- #{name}#{" (#{FEATURES[name]})" if FEATURES[name]}" }.join("\n")}

        Card statements often show a different merchant name than the receipt does, and a transaction's amount can
        differ from the receipt's total (tips, foreign currency), so weigh all of the evidence together.

        Precision matters much more than coverage: attaching a receipt to the wrong transaction is far worse than
        suggesting nothing. Choose a candidate only when you are confident, and otherwise return no transaction.
      PURPOSE
    end

    # The farthest a candidate may be from the receipt and still be suggested (the receipt bin's threshold).
    MAX_DISTANCE = 50

    # Candidates beyond this many (most recent first) aren't offered to either path.
    MAX_CANDIDATES = 200

    # What each feature of a receipt means. The baseline's extraction prompt lists all of them, and the model's
    # purpose the ones it reads to match, so the guidance is the same words in both.
    FEATURES = {
      subtotal_amount_cents: nil,
      total_amount_cents: "the amount likely to be charged to a credit card",
      currency: "3-digit ISO 4217 currency code",
      card_last_four: nil,
      date: "in the format of YYYY-MM-DD",
      merchant_url: "URL for merchant's primary website including https, if available",
      merchant_name: "short recognizable concise common name without identifiers or order numbers",
      merchant_zip_code: "if available",
      transaction_memo: "a good memo includes quantity (if it's more than one), the item(s) purchased, and the merchant. pretend someone will use the memos in the sentence, \"In this transaction, I purchased (a) <memo>\" where <memo> is what you generate. some good examples are \"🏷️ 5,000 Event stickers from StickerMule\", \"💧 Office water supply from Culligan\", \"🔌 USB-C cable for MacBook\", \"💾 10 Airtable team seats for December\", and \"🚕 Uber to SFO Airport\". avoid generic quantifiers like \"multiple\", \"many\", or \"assorted\", using improper capitalization, unnecessarily verbose descriptions, addresses, and transaction/merchant/order IDs. Ensure memos are less than 60 characters."
    }.freeze

    # The features the model reads off the receipt to choose a candidate.
    MATCHING_FEATURES = %i[total_amount_cents date card_last_four merchant_name merchant_zip_code].freeze

    # The baseline's system prompt for reading a receipt's text. Don't change it (or EXTRACTION_MODEL, or how
    # extract_features asks): the baseline is what the model is measured against.
    EXTRACTION_PROMPT = [
      "You are a helpful assistant that extracts important features from receipts. You must extract the following features in JSON format:",
      FEATURES.map { |name, guidance| guidance ? "#{name} // #{guidance}" : name.to_s }.join("\n"),
      "If you can't extract a feature, or if you can't find any features, return null for the respective keys."
    ].join("\n\n").concat("\n").freeze

    EXTRACTION_MODEL = "gpt-5.6-luna"

    squishling model: "gpt-5.6-terra",
               # Each call is named after its receipt, so feedback and the run's event can find it (the id goes to
               # Coolhand as the request's client_unique_id, so it holds no personal data).
               call_id: ->(**) { ReceiptMatch::Events.call_id_for(@receipt) },
               apprentice_mode: {
                 when: ->(**) { shadow? },
                 # Both paths agree when they pick the same transaction (or both pick none).
                 compare: ->(ruby, llm, **) { ruby.ledger_item_id == llm.ledger_item_id },
                 report: ->(ruby:, llm:, match:, error:, metadata:, **) {
                   ReceiptMatch::Events.record_run!(ruby:, llm:, match:, error:, metadata:)
                 }
               }

    # The receipt's file, which Squishling reads for the model (an image as pixels, a PDF as a document, a text file
    # as text). Context is read after `when:`, so nothing is read unless a shadow run happens. Images are scaled
    # down first, and any file Squishling can't read is refused, which a shadow run reports as its error.
    squish_context :file

    squish_sanitize do |value:, **|
      ReceiptMatch::Images.picture?(value) ? ReceiptMatch::Images.scale(value) : value
    end

    # The transactions to choose from, as the data the matcher itself uses (see Match.candidate). It goes in the
    # prompt rather than the call's arguments, so the model is given the values it needs and not the class's code.
    append_to_purpose lambda {
      "The candidate transactions, as JSON:\n\n```json\n#{JSON.pretty_generate(@candidates)}\n```"
    }

    output_schema do
      optional :ledger_item_id, description: "The ledger_item_id of the matching candidate, or null when none of them matches." do
        string
      end
      number :confidence, description: "How likely it is that the chosen candidate is the right one, from 0 to 1. Use 0 when there is no match."
      optional :rationale, description: "One short sentence on what decided it. Don't repeat card numbers or addresses." do
        string
      end
    end

    # receipt: the receipt being matched. candidates: Match.candidate for each of the user's charges missing a
    # receipt (at most MAX_CANDIDATES). extracted: the receipt once ReceiptService::Extract has read it (the same
    # record, passed by whoever ran the extraction), or nil when it hasn't been read (nothing to compare then).
    def initialize(receipt:, candidates: [], extracted: nil)
      @receipt = receipt
      @candidates = candidates
      @extracted = extracted
    end

    def call
      scored = @candidates.each_with_index.filter_map { |candidate, index| (d = distance(candidate)) && [candidate, d, index] }
      # Ties go to the first candidate (the newest charge), not an arbitrary one. This pick is only what's recorded
      # and compared with the model's: the receipt bin and email auto-attach rank with #distance and never see it.
      best, best_distance = scored.select { |_, d, _| d <= MAX_DISTANCE }
                                  .min_by { |_, d, index| [d, index] }

      {
        ledger_item_id: best&.fetch(:ledger_item_id),
        confidence: best ? (1 - best_distance / 100.0).round(3) : 0.0,
        rationale: nil
      }
    end

    # Runs the match for the model's sake. The Ruby answer is returned, but Suggest doesn't use it (it scores every
    # candidate itself with #distance); the call is what lets the model read the receipt alongside the matcher,
    # when shadow? allows. A name of its own so a call whose result is dropped reads as meant, not as a bug.
    def shadow! = call

    # The Coolhand client_unique_id of the request that read a receipt (extract_features), which feedback on its
    # suggested memo names (see ReceiptMatch::Feedback). Extraction runs once per receipt, so it's stable.
    def self.extract_client_id(receipt)
      "receipt-extract:#{receipt.id}"
    end

    # The baseline's reading of a receipt: its text into FEATURES, as JSON, by EXTRACTION_MODEL. It's done as it
    # always was (the same model, prompt, truncation and parsing, no schema, no retries) so the baseline stays
    # comparable; only the transport is RubyLLM, pinned to the same request (chat completions, a system message).
    # Returns the features, or nil when the model's answer isn't JSON. Named in Coolhand after the receipt, so
    # feedback on its suggested memo can find it.
    def self.extract_features(receipt, text)
      context = RubyLLM.context do |config|
        config.openai_api_key = Credentials.fetch(:OPENAI, :RECEIPT_EXTRACTION)
        config.openai_use_system_role = true
        config.max_retries = 0
        config.request_timeout = 60
      end
      chat = context.chat(model: EXTRACTION_MODEL, provider: :openai, protocol: :chat_completions).with_instructions(EXTRACTION_PROMPT)

      response = Coolhand.with_context(
        reporter: "hcb",
        workload: { key: "ReceiptService::Match.extract_features", name: "ReceiptService::Match.extract_features",
                    description: "Reads a receipt's text into structured features and a suggested memo"
},
        template: { key: "ReceiptService::Match.extract_features/chat", name: "ReceiptService::Match.extract_features · chat" },
        client_unique_id: extract_client_id(receipt)
      ) { chat.ask(text.truncate(80_000, omission: "...#{text.last(40_000)}")) }

      ai_response = response.content
      if ai_response.starts_with?("```json") && ai_response.ends_with?("```")
        ai_response = ai_response[7..-4]
      end

      begin
        JSON.parse(ai_response).yield_self { |r| r.is_a?(Array) ? r.first : r }.with_indifferent_access # JSON given by ChatGPT, may fail. The `yield_self` handles ChatGPT returning an array.
      rescue JSON::ParserError
        nil
      end
    end

    # A candidate charge as plain data (it is sent to the LLM as JSON, so never an ActiveRecord object).
    def self.candidate(ledger_item)
      card_charge = ledger_item.linked_object if ledger_item.linked_object_type == "CardCharge"
      authorization = card_charge&.raw_pending_stripe_transaction
      stripe_merchant = card_charge&.stripe_merchant_data || {}

      {
        ledger_item_id: ledger_item.public_id,
        amount_cents: ledger_item.amount_cents, # negative: money out of the organization
        merchant_amount_cents: authorization&.stripe_transaction&.[]("merchant_amount"), # in the merchant's currency
        date: (authorization&.created_at || ledger_item.datetime).to_date,
        card_last4: card_charge&.stripe_card&.last4,
        merchant_name: stripe_merchant["name"],
        merchant_zip: stripe_merchant["postal_code"]
      }
    end

    # How far a candidate is from the receipt, from 0 (every check passes) to 100 (none does): the weighted share
    # of checks that miss. A check that can't be made (a card that reports no postal code) doesn't count.
    # Nil when the receipt hasn't been read. Also used to rank every candidate for the receipt bin.
    def distance(candidate)
      return if @extracted.nil?

      distances = {
        amount_cents: {
          value: @extracted.extracted_total_amount_cents && ((candidate[:merchant_amount_cents] || candidate[:amount_cents]).abs - @extracted.extracted_total_amount_cents.abs).abs == 0 ? 0 : 1,
          weight: 200,
        },
        card_last_four: {
          value: @extracted.extracted_card_last4 == candidate[:card_last4] ? 0 : 1,
          weight: 200,
        },
        date: {
          value: begin
            if @extracted.extracted_date.present?
              days = (candidate[:date] - @extracted.extracted_date.to_date).abs

              if days <= 1
                0
              elsif days <= 5
                0.2 + 0.8 * (days / 5)
              else
                1
              end
            else
              1
            end
          end,
          weight: 100,
        },
        merchant_zip_code: {
          value: begin
            card_zip = candidate[:merchant_zip]
            if card_zip == "00000"
              nil
              # https://mapofzipcodes.com/blog/00000-zip-code
              # many postal codes are reported as 000000, and we don't
              # want a lack of information to hurt pairing suggestions
            else
              zip_distance = (card_zip.to_i - @extracted.extracted_merchant_zip_code.to_i).abs
              if zip_distance.zero?
                0
              elsif zip_distance < 75
                0.5
              else
                1
              end
            end
          end,
          weight: 50,
        },
        merchant_name: {
          # the receipt's name is found inside the name the card statement shows
          value: @extracted.extracted_merchant_name && candidate[:merchant_name].to_s.downcase.include?(@extracted.extracted_merchant_name.downcase) ? 0 : 1,
          weight: 50,
        }
      }

      features = distances.values.reject { |data| data[:value].nil? }

      value = features.map { |data| data[:value] * data[:weight] }.sum.to_f
      weight = features.map { |data| data[:weight] }.sum.to_f

      value / weight * 100
    end


    private

    def file
      @receipt.file
    end

    # Whether the model reads this receipt alongside the Ruby matcher (the apprentice `when:`): only receipts still
    # in the receipt bin, with something to match against.
    def shadow?
      @candidates.any? && Receipt.in_receipt_bin.exists?(@receipt.id)
    end

  end
end
