# frozen_string_literal: true

module AdminMcp
  # Decides and runs requests. Everything is checked again here: hours may have
  # passed since the agent asked (A10).
  class Runner
    # What's true now isn't what the approver was shown.
    class Changed < StandardError; end

    # Errors whose message is written for people. Others could say anything.
    READABLE = [
      Error, DisbursementService::Create::UserError, ActiveRecord::RecordInvalid, AASM::InvalidTransition,
      Governance::Admin::Transfer::ApprovalAttempt::DeniedError, Governance::Admin::Transfer::Limit::MissingApprovalLimitError
    ].freeze

    def initialize(submission)
      @submission = submission
      @connection = submission.connection
    end

    # Runs a request that needs nobody's approval.
    def run!
      raise ArgumentError, "This needs approval" if @submission.actions.any?(&:needs_approval?)

      start!(nil)
      run_all(@connection.user)
    end

    # `digest` is what the approval page was showing (A4). `confirmed` are the
    # ids of the risky actions the approver ticked one by one (A9).
    def approve!(by:, digest:, confirmed: [])
      raise Authz::Forbidden unless self.class.can_decide?(@submission, by)
      raise Changed if digest != self.class.digest(@submission)
      raise Error, "Tick each risky action to approve it." if (self.class.risky(@submission).map(&:id) - confirmed.map(&:to_i)).any?

      start!(by)
      run_all(by)
    end

    class << self
      # A3: whoever could do or approve every action themselves.
      def can_decide?(submission, user)
        submission.actions.all? do |action|
          next false if action.handler.owner_only? && user.id != submission.connection.user_id

          action.handler.authorize!(user)
          true
        rescue Authz::NotAuthorized, Error
          false
        end
      end

      # A9: fixed rules, so the same action always looks the same. HCB works them
      # out; nothing the agent says counts.
      def risky(submission) = submission.actions.select { |action| risky?(action) }

      def risky?(action) = action.handler.high_stakes?

      # Everything the page's facts rest on. Reading it twice and getting the
      # same answer means what's about to happen is what the approver saw.
      def digest(submission)
        Digest::SHA256.hexdigest(submission.actions.map { |action| [action.id, action.kind, action.params, safe_state(action), safe_risks(action)] }.to_json)
      end

      def safe_state(action)
        action.handler.state
      rescue Error => e
        { "problem" => e.message }
      end

      def safe_risks(action)
        action.handler.risks
      rescue Error => e
        [e.message]
      end

    end

    private

    # Only one caller gets past here, so a double click runs it once (A17).
    def start!(decider)
      @submission.with_lock do
        raise Error, "This request is already #{@submission.status}." unless @submission.waiting?

        # Kept as it was, since the facts change once this has run (A5, A13).
        @submission.actions.each { |action| action.update!(shown: SubmissionPresenter.snapshot(action)) }
        @submission.update!(status: :running, decided_by: decider, decided_at: (Time.current if decider))
      end
    end

    def run_all(by)
      @submission.actions.slice_when { |a, b| a.atomic_group != b.atomic_group || a.atomic_group.nil? }.each do |steps|
        steps.first.atomic_group ? run_together(steps, by) : run_one(steps.first, by)
      end
      @submission.update!(status: :finished)
      @submission
    end

    def run_one(action, by)
      return unless ready?(action)

      action.update!(status: :running, approved_by: (by if action.needs_approval?))
      if action.handler.atomic?
        Action.transaction(requires_new: true) { perform(action, by) }
      else
        perform(action, by)
      end
    rescue => e
      fail!(action, e)
    end

    # BEGIN ... COMMIT: all of them or none, for steps that make no sense apart,
    # like money going through an organization on its way to another.
    def run_together(steps, by)
      return unless steps.all? { |action| ready?(action, within: steps) }

      failed = nil
      error = nil
      Action.transaction(requires_new: true) do
        steps.each do |action|
          failed = action
          action.approved_by = by if action.needs_approval?
          perform(action, by)
        end
        failed = nil
      rescue => e
        error = e
        raise ActiveRecord::Rollback
      end
      return if failed.nil?

      steps.each do |action|
        action.reload
        action == failed ? fail!(action, error) : action.update!(status: :not_run, error: "Step #{failed.position} failed, and these run together or not at all.")
      end
    end

    def ready?(action, within: [])
      blocker = @submission.actions.find { |other| action.depends_on.include?(other.position) && !other.done? && within.exclude?(other) }
      return true if blocker.nil?

      [action, *within].uniq.each { |step| step.update!(status: :not_run, error: "It needed step #{blocker.position}, which didn't work.") }
      false
    end

    def perform(action, by)
      check!(action, by)
      outcome = action.handler.run!(by)
      # Assigned before asking the handler for the record: it reads the result.
      action.result = outcome.fetch(:result, {}).deep_stringify_keys
      action.changes_made = outcome.fetch(:changes, {})
      action.update!(status: :done, ran_at: Time.current, error: nil, record_type: action.handler.record&.class&.base_class&.name, record_id: action.handler.record&.id)
    end

    def check!(action, by)
      connection = Connection.find(@connection.id)
      raise Error, "The agent was disconnected." unless connection.active?
      raise Error, "#{connection.user.name} has blocked this agent from doing this." if connection.rule_for(action.kind) == "blocked"

      handler = action.fresh_handler
      begin
        handler.authorize!(connection.effective_user)
      rescue Authz::NotAuthorized
        raise Error, "#{connection.user.name} can't do this any more."
      end
      raise Error, "The agent is now limited to other records." if handler.outside_limits?

      handler.authorize!(by) if action.needs_approval?
      handler.check!
    end

    def fail!(action, error)
      message = case error
                when *READABLE then error.message
                when Authz::NotAuthorized then "Whoever approved this can't do it any more."
                else
                  Rails.error.report(error, handled: true, context: { admin_mcp_action_id: action.id })
                  "Something went wrong in HCB.#{" It may have gone through anyway, so check before trying again." unless action.handler.atomic?}"
                end
      action.reload.update!(status: :failed, error: message, ran_at: Time.current)
    end

  end
end
