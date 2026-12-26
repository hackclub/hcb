# frozen_string_literal: true

module AdminMcp
  # What the approval page shows. It has to make sense to someone who never saw
  # the chat (A6), and keep the agent's word apart from what HCB knows (A5).
  class SubmissionPresenter
    Step = Data.define(:action, :sentence, :facts, :risks, :risky, :problem, :changed, :touched)

    AGENT_WORK_WINDOW = 30.days

    attr_reader :submission

    def initialize(submission)
      @submission = submission
    end

    def steps = @steps ||= submission.actions.map { |action| step(action) }
    def digest = @digest ||= Runner.digest(submission)

    def headline = steps.one? ? steps.first.sentence : "#{steps.size} actions"

    # Everything the page says about an action, to keep.
    def self.snapshot(action)
      { sentence: action.handler.sentence, facts: mark_agent_text(action, action.handler.facts), risks: action.handler.risks, risky: Runner.risky?(action) }
    rescue Error => e
      { sentence: action.kind.humanize, facts: [], risks: [e.message], risky: false }
    end

    # A memo, note or name the agent chose reads like any other fact otherwise.
    def self.mark_agent_text(action, facts)
      facts.map { |fact| action.params.values.include?(fact[:value]) ? fact.merge(from_agent: true) : fact }
    end

    private

    # Decided ones show what was there when they were decided.
    def step(action)
      if action.shown.present?
        shown = action.shown.deep_symbolize_keys
        return Step.new(action:, **shown.slice(:sentence, :facts, :risks, :risky), problem: nil, changed: [], touched: [])
      end

      handler = action.handler
      Step.new(
        action:, sentence: handler.sentence, facts: self.class.mark_agent_text(action, handler.facts), risks: handler.risks, risky: Runner.risky?(action),
        problem: (problem_with(handler) if action.waiting?),
        changed: (action.waiting? ? changes_since(action) : []),
        touched: (action.waiting? ? agent_work_on(handler.related_records) : [])
      )
    rescue Error => e
      Step.new(action:, sentence: action.kind.humanize, facts: [], risks: [], risky: false, problem: e.message, changed: [], touched: [])
    end

    # It would fail if approved now, so say so before anyone bothers.
    def problem_with(handler)
      handler.check!
      nil
    rescue Error => e
      e.message
    end

    def changes_since(action)
      now = action.handler.state.as_json
      action.state_at_request.filter_map { |name, before| { name:, before:, now: now[name] } if now[name] != before }
    end

    # Comments, tags and memos agents left on these records recently: an
    # approver could take them for a colleague's.
    def agent_work_on(records)
      return [] if records.empty?

      records.map { |record| Action.done.where(undone_at: nil, record_type: record.class.base_class.name, record_id: record.id) }
             .reduce(:or)
             .where(ran_at: AGENT_WORK_WINDOW.ago..).includes(submission: :connection).order(ran_at: :desc).limit(10).to_a
    end

  end
end
