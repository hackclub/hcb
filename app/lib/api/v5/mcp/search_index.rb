# frozen_string_literal: true

module Api
  module V5
    module Mcp
      # Finds operations by what they're about. The words of an operation's ID and
      # keywords count for more than the ones in its description.
      module SearchIndex
        WEIGHTS = { id: 5, keywords: 4, summary: 3, description: 1 }.freeze
        STOP_WORDS = %w[a an and the to of in on for with my i how do can is it all].freeze

        class << self
          def search(query, scopes:, limit: 10)
            wanted = words(query)

            usable = entries.select { |operation, _| operation.scopes.all?(&scopes) }
            scored = usable.map { |operation, fields| [operation, score(wanted, fields)] }.select { |_, score| score.positive? }
            scored.sort_by { |operation, score| [-score, operation.id] }.first(limit).map(&:first)
          end

          def reset! = @entries = nil

          private

          def entries
            @entries ||= OperationRegistry.all.select(&:mcp?).map do |operation|
              [operation, { id: words(operation.id.tr("._", " ")), keywords: words(operation.keywords.join(" ")), summary: words(operation.summary), description: words(operation.description) }]
            end
          end

          def score(wanted, fields)
            wanted.sum do |word|
              WEIGHTS.sum { |field, weight| fields[field].include?(word) ? weight : 0 }
            end
          end

          # "Cards" and "card" are the same word
          def words(text)
            text.to_s.downcase.scan(/[a-z0-9]+/).reject { |word| STOP_WORDS.include?(word) }.map(&:singularize).uniq
          end

        end
      end
    end
  end
end
