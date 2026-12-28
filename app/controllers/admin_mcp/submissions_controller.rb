# frozen_string_literal: true

module AdminMcp
  # Where people decide what agents asked for. An agent only ever has a token
  # for /admin/mcp, which doesn't work here.
  class SubmissionsController < ApplicationController
    before_action :refuse_impersonation, only: [:approve, :reject]
    before_action :set_submission, except: :index

    def index
      authorize! Submission, to: :index?
      waiting = Submission.waiting.includes(:actions, connection: :user).order(:created_at).limit(200)
      # Oldest first, but ones with something risky above the rest.
      @waiting = waiting.select { |submission| allowed_to?(:show?, submission) }.sort_by.with_index { |submission, index| [Runner.risky(submission).any? ? 0 : 1, index] }
      @recent = Submission.where.not(status: "waiting").joins(:connection).where(connection: { user_id: current_user.id }).includes(:actions, :decided_by, connection: :user).order(id: :desc).limit(30)
    end

    def show
      authorize! @submission
      @presenter = SubmissionPresenter.new(@submission)
    end

    def approve
      authorize! @submission
      return unless enforce_sudo_mode

      Runner.new(@submission).approve!(by: current_user, digest: params[:digest], confirmed: Array(params[:confirmed]))
      failed = @submission.actions.reload.reject(&:done?).size
      redirect_to admin_mcp_submission_path(@submission), flash: failed.zero? ? { success: "Done" } : { error: "#{helpers.pluralize(failed, "action")} didn't work. See below." }
    rescue Runner::Changed
      redirect_to admin_mcp_submission_path(@submission), flash: { error: "Something changed while you were looking, so nothing has run. Check the details again." }
    rescue Error => e
      redirect_to admin_mcp_submission_path(@submission), flash: { error: e.message }
    end

    def reject
      authorize! @submission
      done = @submission.reject!(by: current_user, note: params[:note].to_s.strip.truncate(2_000))
      redirect_to admin_mcp_submissions_path, flash: done ? { success: "Rejected. The agent can see your note." } : { error: "This was already decided." }
    end

    private

    def set_submission
      @submission = Submission.includes(:actions, connection: :user).find(params[:id])
    end

    # An approval has to be the approver's own.
    def refuse_impersonation
      return unless current_session&.impersonated?

      skip_verify_authorized!
      redirect_to admin_mcp_submissions_path, flash: { error: "You can't decide this while impersonating someone." }
    end

  end
end
