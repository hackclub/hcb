# frozen_string_literal: true

namespace :v5 do
  namespace :openapi do
    desc "Write openapi/v5/openapi.json"
    task build: :environment do
      Api::V5::Openapi::Builder.write
    end
  end
end
