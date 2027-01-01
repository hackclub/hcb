# frozen_string_literal: true

# Writes an ApiEvent whenever the record changes, wherever the change comes
# from: the website, a job, a webhook or the API.
#
#   emits_api_events as: "tag", organization: :event, watch: %i[label color]
#
# as:           the public name of the object
# organization: a method or lambda giving the organization(s), one event each
# user:         a method or lambda giving the person it belongs to
# audience:     :readers, :managers, :user, a list of them, or a lambda. Used
#               once the record is gone and can't be asked about
# rule:         the policy rule that decides who sees it (default: api_show?)
# watch:        the columns behind public fields. Others don't count as a change
# only:         the verbs to write, when not all of created, updated, deleted
# id:           a lambda giving the public ID, when it isn't the record's own
# if:           a method or lambda. No event while it's false
#
# The callbacks run inside the transaction that makes the change, on purpose:
# an event exists exactly when its change does.
module ApiEventEmitting
  extend ActiveSupport::Concern

  OPTIONS = %i[as organization user audience rule watch only id if].freeze

  included do
    class_attribute :api_event_options, instance_accessor: false
  end

  class_methods do
    def emits_api_events(as:, **options)
      unknown = options.keys - OPTIONS
      raise ArgumentError, "unknown options: #{unknown.join(", ")}" if unknown.any?

      self.api_event_options = { as:, **options }.freeze
      verbs = Array(options.fetch(:only, %i[created updated deleted]))

      after_create { emit_api_event(:created) } if verbs.include?(:created)
      after_update { emit_api_event(:updated) if api_event_worthy_change? } if verbs.include?(:updated)
      after_destroy { emit_api_event(:deleted) } if verbs.include?(:deleted)
    end
  end

  private

  def api_event_worthy_change?
    self.class.api_event_options.fetch(:watch, []).any? { |column| saved_change_to_attribute?(column) }
  end

  def emit_api_event(verb)
    options = self.class.api_event_options
    condition = options[:if]
    return if condition && !(condition.is_a?(Symbol) ? send(condition) : instance_exec(&condition))

    ApiEvent.write(self, verb, options)
  end
end
