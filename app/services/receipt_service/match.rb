# frozen_string_literal: true

module ReceiptService
  # Which of a user's card charges that are missing a receipt does a receipt belong to?
  #
  # This is a Squishling class in apprentice mode (https://github.com/Coolhand-Labs/squishling): the Ruby
  # implementation below is the matching the receipt bin has always done (OCR text, read into features by an LLM in
  # ReceiptService::Extract, scored against each candidate), and it answers every call. When
  # `apprentice_mode: { when: }` allows it, a model reads the receipt's file alongside it, on the same candidates. The
  # two answers are compared and reported to Coolhand, so the model can be measured against this code before it
  # serves anything.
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

        #{MATCHING_FEATURES.map { |name| "- #{name}#{" (#{Extract::FEATURES[name]})" if Extract::FEATURES[name]}" }.join("\n")}

        Card statements often show a different merchant name than the receipt does, and a transaction's amount can
        differ from the receipt's total (tips, foreign currency), so weigh all of the evidence together.

        Precision matters much more than coverage: attaching a receipt to the wrong transaction is far worse than
        suggesting nothing. Choose a candidate only when you are confident, and otherwise return no transaction.
      PURPOSE
    end

    # The farthest a candidate may be from the receipt and still be suggested (the receipt bin's threshold).
    MAX_DISTANCE = 50

    # The model sees only this many candidates, newest first. The bin scores all eligible charges.
    MAX_CANDIDATES = 200

    # The features the model reads off the receipt to choose a candidate, in the words Extract::FEATURES gives them.
    MATCHING_FEATURES = %i[total_amount_cents date card_last_four merchant_name merchant_zip_code].freeze

    squishling model: "gpt-5.6-terra",
               # Each call is named after its receipt, so feedback and the run's event can find it (the id goes to
               # Coolhand as the request's client_unique_id, so it holds no personal data).
               call_id: ->(**) { ReceiptService::MatchLog.call_id_for(@receipt) },
               apprentice_mode: {
                 when: ->(**) { shadow? },
                 # Both paths agree when they pick the same transaction (or both pick none).
                 compare: ->(ruby, llm, **) { ruby.ledger_item_id == llm.ledger_item_id },
                 report: ->(ruby:, llm:, match:, error:, metadata:, inputs:) {
                   ReceiptService::MatchLog.record_run!(ruby:, llm:, match:, error:, metadata:, offered_ids: inputs.fetch(:offered_ids, []))
                 }
               }

    # The receipt's file, which Squishling reads for the model (an image as pixels, a PDF as a document, a text file
    # as text). Context is read after `when:`, so nothing is read unless a shadow run happens. Images are scaled
    # down first, and any file Squishling can't read is refused, which a shadow run reports as its error.
    squish_context :file

    squish_sanitize do |value:, **|
      ReceiptService::ReceiptImage.picture?(value) ? ReceiptService::ReceiptImage.scale(value) : value
    end

    squish_sanitize do |value:, path:|
      path == "arguments" ? value.except("offered_ids") : value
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

    squish_validate do |result, **|
      if result.ledger_item_id && @candidates.none? { |candidate| candidate[:ledger_item_id] == result.ledger_item_id }
        "ledger_item_id must identify an offered candidate"
      end
    end

    # receipt: the receipt being matched. candidates: Match.candidate for each of the user's charges missing a
    # receipt (at most MAX_CANDIDATES). extracted: the receipt once ReceiptService::Extract has read it (the same
    # record, passed by whoever ran the extraction), or nil when it hasn't been read (nothing to compare then).
    def initialize(receipt:, candidates: [], extracted: nil, ruby_result: nil)
      @receipt = receipt
      @candidates = candidates
      @extracted = extracted
      @ruby_result = ruby_result
    end

    def call(offered_ids: nil)
      return @ruby_result if @ruby_result

      scored = @candidates.each_with_index.filter_map { |candidate, index| (d = distance(candidate)) && [candidate, d, index] }
      best, best_distance = scored.select { |_, d, _| d <= MAX_DISTANCE }
                                  .min_by { |_, d, index| [d, index] }

      self.class.result_for(best&.fetch(:ledger_item_id), best_distance)
    end

    def self.result_for(ledger_item_id, distance)
      {
        ledger_item_id:,
        confidence: distance ? (1 - distance / 100.0).round(3) : 0.0,
        rationale: nil
      }
    end

    def shadow!
      Coolhand.with_capture { call(offered_ids: @candidates.pluck(:ledger_item_id)) }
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
        card_last_four: card_charge&.stripe_card&.last4,
        merchant_name: stripe_merchant["name"],
        merchant_zip_code: stripe_merchant["postal_code"]
      }
    end

    # How far a candidate is from the receipt, from 0 (every check passes) to 100 (none does): the weighted share
    # of checks that miss. The literal "00000" postal-code placeholder is skipped.
    # Nil when the receipt hasn't been read. Also used to rank every candidate for the receipt bin.
    def distance(candidate)
      return if @extracted.nil?

      distances = {
        amount_cents: {
          value: @extracted.extracted_total_amount_cents && ((candidate[:merchant_amount_cents] || candidate[:amount_cents]).abs - @extracted.extracted_total_amount_cents.abs).abs == 0 ? 0 : 1,
          weight: 200,
        },
        card_last_four: {
          value: @extracted.extracted_card_last4 == candidate[:card_last_four] ? 0 : 1,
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
            card_zip = candidate[:merchant_zip_code]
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

    # A queued comparison has the result saved while the receipt was in the bin, even if it has since been attached.
    def shadow?
      @candidates.any? && (@ruby_result || Receipt.in_receipt_bin.exists?(@receipt.id))
    end

  end
end
