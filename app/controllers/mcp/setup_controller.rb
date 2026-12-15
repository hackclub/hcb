# frozen_string_literal: true

module Mcp
  # The setup playbook AI assistants fetch when someone pastes "Set up HCB for
  # me…" from Settings → Integrations. It's written for the assistant: how to
  # add HCB's MCP server to whichever client it is, then verify and report.
  # Served from HCB itself so assistants can trust where it came from.
  class SetupController < ActionController::Base # rubocop:disable Rails/ApplicationController -- public file for assistants: no sign-in, Pundit or layout
    before_action :require_launched

    def show
      response.headers["Cache-Control"] = "public, max-age=600"
      render formats: [:md], layout: false, content_type: "text/markdown"
    end

    private

    def require_launched
      head :not_found unless HcbMcp.launched?
    end

  end
end
