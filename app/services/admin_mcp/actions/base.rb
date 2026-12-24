# frozen_string_literal: true

module AdminMcp
  module Actions
    # One kind of action. The same object is asked at every step: when the agent
    # submits it, on the approval page, when it runs, and when it's undone.
    class Base
      class << self
        attr_reader :table, :operation, :about, :example, :required, :optional, :approval_note, :sets

        # `sets` is the column an UPDATE must change, and to what, for tables
        # where different values mean different actions.
        def writes(table, operation, about:, example:, required: [], optional: [], approval: "always", sets: nil)
          @table = table.to_s
          @operation = operation.to_s
          @about = about
          @example = example
          @required = required.map(&:to_s)
          @optional = optional.map(&:to_s)
          @approval_note = approval
          @sets = sets
        end

        def kind = name.demodulize.underscore
        def title = kind.humanize

      end

      LARGE_CENTS = 1_000_000

      attr_reader :action

      delegate :connection, to: :action

      def initialize(action)
        @action = action
      end

      # Raises unless `user` could do this in HCB themselves. Asked of the
      # agent's person when it's submitted, and of whoever approves it.
      def authorize!(user) = raise(NotImplementedError)

      # Raises an Error if this can't work as things stand. Asked again when it runs.
      def check! = nil

      # A2: nothing leaves HCB or goes public, nobody is told, nobody's access
      # changes, and HCB can put it back. Judged on this record, not on the kind
      # of action. Anything unsure says no.
      def internal_and_reversible? = false

      # Whether a step that uses an earlier one's result has to wait for a person,
      # because what it does to that record can't be judged until it exists.
      def judged_by_earlier_steps? = true

      def run!(by) = raise(NotImplementedError)
      def reversible? = false
      def undo!(_by) = raise(NotImplementedError)

      # Whether it only touches HCB's database, so it can be rolled back with others.
      def atomic? = true

      # What the approver reads: one sentence, HCB's facts, and what's risky.
      def sentence = self.class.title
      def facts = []
      def risks = []
      def money_cents = nil

      # A9: gets its own colour and its own tick on the approval page. Only what
      # really needs it: when everything is flagged, people stop reading.
      def high_stakes? = owner_only?

      # The rule for anything that sends money.
      def risky_money? = money_cents > LARGE_CENTS || risks.size >= 2

      # Every organization this touches, and the card grant it's on, for the
      # agent's limits (R6). All of the organizations must be ones it's limited to.
      def organization_ids = []
      def card_grant_id = nil

      def outside_limits?
        limits = connection.limits or return false
        return false if card_grant_id && limits["card_grants"]&.include?(card_grant_id)

        (organization_ids.compact - limits.fetch("organizations", [])).any?
      end

      # Records whose comments and tags might sway the approver (A6).
      def related_records = []
      # Records the result is about, for the history.
      def record = nil

      # What approving relied on. If it changes, the approval no longer holds.
      def state = {}

      # Only the agent's own person can decide (R7), rather than anyone who could.
      def owner_only? = false

      private

      def params = action.params

      # A value, or what an earlier step made once that has run.
      def param(name)
        value = params[name.to_s]
        return value unless value.is_a?(Hash) && value.key?("ref")

        earlier_step(value["ref"])&.result&.fetch("id", nil)
      end

      def pending_ref(name)
        value = params[name.to_s]
        value["ref"] if value.is_a?(Hash) && value.key?("ref") && param(name).nil?
      end

      def earlier_step(label) = siblings.find { |step| step.label == label }
      def siblings = action.submission ? action.submission.actions.to_a : []

      # nil when an earlier step will create it. Says the same thing whether the
      # record is missing or just not this agent's to see.
      def find(model, name, noun, table: nil)
        return if pending_ref(name)

        id = param(name)
        found = model.find_by(id:) if id.to_s.match?(/\A\d+\z/)
        visible = found && (table.nil? || !access.filtered? || Reader.new(access).visible_ids(table, [found.id]).any?)
        visible ? found : raise(Error, "There's no #{noun} with id #{id.inspect} that you can see.")
      end

      def access = @access ||= Access.new(connection)

      # An organization an earlier step creates can't be checked yet. Creating it
      # is the harder thing to be allowed, and this is asked again when it runs.
      def authorize_organization!(user, organization, rule)
        organization ? authz(user).authorize!(organization, to: rule) : authz(user).authorize!(Event, to: :create?)
      end

      def organization_name(organization) = organization&.name || "the new organization"

      def integer(name, positive: false)
        value = Integer(param(name).to_s, exception: false)
        raise Error, "#{name} must be a whole number#{" above zero" if positive}." if value.nil? || (positive && value <= 0)

        value
      end

      def text(name, max: 2_000, required: false)
        value = param(name).to_s.strip
        raise Error, "#{name} can't be blank." if required && value.blank?
        raise Error, "#{name} is too long. Keep it under #{max} characters." if value.length > max

        value.presence
      end

      def truthy?(name, default: false)
        value = param(name)
        value.nil? ? default : ActiveModel::Type::Boolean.new.cast(value)
      end

      # The same checks the agent sees in transfer_reviews and payment_reviews, so
      # whoever approves isn't told less than the agent was.
      def review(table, where)
        @review ||= begin
          columns = %w[worth_checking before after]
          before, after = table == "transfer_reviews" ? %w[from_balance_before_cents from_balance_after_cents] : %w[balance_before_cents balance_after_cents]
          columns.zip(Reader.new(access).query("SELECT worth_checking, #{before}, #{after} FROM #{table} WHERE #{where}").rows.first.to_a).to_h
        end
      end

      # The balance alone is easy to misread, since HCB has usually taken a
      # waiting payment off it already.
      def balance_fact(review)
        return if review["before"].nil?

        { label: "The sender has", value: money(review["before"]), detail: "Not counting this. #{money(review["after"])} left if the money goes out" }
      end

      def authz(user) = Authz.for(user)
      def money(cents) = ApplicationController.helpers.number_to_currency(cents.to_i / 100.0)
      def urls = Rails.application.routes.url_helpers

      def organization_fact(label, organization, name = nil)
        if organization
          { label:, value: organization.name, url: urls.event_url(organization), detail: organization.description.presence&.truncate(280) || "No mission written", user_written: true }
        else
          { label:, value: "The organization step #{earlier_step(pending_ref(name))&.position} creates", detail: "This only runs if that step works" }
        end
      end

    end
  end
end
