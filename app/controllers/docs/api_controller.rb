# frozen_string_literal: true

module Docs
  class ApiController < ActionController::Base
    skip_before_action :verify_authenticity_token

    def v3
      # Renders the Stoplight viewer for our V3 API's Swagger docs
    end

    def v4
      # Renders the Stoplight viewer for our V4 API's OpenAPI docs
    end

    def v4_openapi
      send_file Rails.root.join("config/openapi/v4.yaml"), type: "application/yaml", disposition: "inline"
    end

  end
end
