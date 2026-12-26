# frozen_string_literal: true

module AdminMcp
  class ActionsController < ApplicationController
    def undo
      action = Action.find(params[:id])
      authorize! action
      return redirect_to(admin_mcp_submission_path(action.submission), flash: { error: "You can't undo this while impersonating someone." }) if current_session&.impersonated?

      action.undo!(by: current_user)
      redirect_back_or_to admin_mcp_submission_path(action.submission), flash: { success: "Undone" }
    rescue Error, ArgumentError, ActiveRecord::RecordInvalid => e
      redirect_back_or_to admin_mcp_submission_path(action.submission), flash: { error: e.message }
    end

  end
end
