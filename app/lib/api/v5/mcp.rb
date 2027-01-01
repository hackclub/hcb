# frozen_string_literal: true

module Api
  module V5
    # The API for AI apps: the same operations, through five tools.
    module Mcp
      # What someone can choose between when they connect an AI app.
      Preset = Data.define(:name, :title, :description, :scopes)

      BOOKKEEPING = %w[transactions:write receipts:write tags:write comments:write uploads:write exports:write].freeze

      class << self
        def presets
          @presets ||= begin
            resources = Openapi::Loader.registry["scopes"].keys
            read = resources.map { |name| "#{name}:read" } + ["events:read"]
            write = resources.map { |name| "#{name}:write" } + %w[events:read uploads:write exports:write]

            [
              Preset.new("read", "Read only", "See your organizations, and change nothing.", read),
              Preset.new("bookkeeping", "Read and bookkeeping", "Also rename and tag transactions, add receipts, and comment.", read + BOOKKEEPING),
              Preset.new("full", "Full access", "Do most things you can. It has to ask you before it sends money or makes other big changes.", write),
            ]
          end
        end

        def default_preset = preset("bookkeeping")
        def preset(name) = presets.find { |preset| preset.name == name }

        # Every scope an AI app can have
        def scopes = @scopes ||= (presets.flat_map(&:scopes) + [McpController::SCOPE]).uniq
      end
    end
  end
end
