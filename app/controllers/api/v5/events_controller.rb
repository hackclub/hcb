# frozen_string_literal: true

module Api
  module V5
    # A feed of what changed, oldest first. A client keeps `next_cursor` and asks
    # again from there, so a change must never appear behind a cursor already given.
    class EventsController < ApplicationController
      operation :index, "events.list", scope: "events:read", paginated: true, organization: :none

      ORDER = [[:xact_id, :asc], [:id, :asc]].freeze

      def index
        organization = find_visible!(Event, v5_params[:organization_id], param: "organization_id") if v5_params[:organization_id]
        acts_on(organization) if organization

        # Read before the rows, so that nothing can settle in between
        horizon = ApiEvent.horizon
        events = filter(v5_scope(ApiEvent.all, organization:)).where(ApiEvent.arel_table[:xact_id].lt(horizon))

        page = starting_now? ? Page.new(records: [], has_more: false, next_cursor: nil) : scan(events)
        @events = page.with(next_cursor: page.next_cursor || resume_from(horizon))
        report_lag(page.records.last) unless page.has_more
      end

      private

      def starting_now? = query_params["after"] == "now"

      def decode_cursor!
        return if starting_now?

        super
        raise Api::V5::Cursor.unusable if @cursor && Time.iso8601(@cursor.last.to_s).before?(ApiEvent::RETENTION.ago)

        @cursor = @cursor&.first(2)
      end

      def scan(events)
        paginate_scanned(events, order: ORDER) { |rows| visible(rows) }
      end

      # A cursor also holds when its event was written, to tell when it's too old.
      def order_values(event, _order) = [event.xact_id, event.id, cursor_value(event.created_at)]

      def page_of(records, &)
        super.tap { |page| @last_scanned = records.first(page_limit).last if page }
      end

      # Where the next request picks up from once the caller has everything.
      def resume_from(horizon)
        keys = if @last_scanned then order_values(@last_scanned, nil)
               elsif @cursor && !starting_now? then [*@cursor, cursor_value(Time.current)]
               else [horizon - 1, 0, cursor_value(Time.current)]
               end

        Api::V5::Cursor.encode(keys, operation: current_operation, filters: cursor_filters)
      end

      def filter(events)
        readable = Openapi::Loader.registry["event_types"].map { |type| type.split(".").first }.uniq
                                  .select { |object| (scope = Openapi::Loader.read_scope(object)) ? api_access.scope?(scope) : object == "export" && api_access.scope?("exports:write") }

        events = events.where(resource_type: readable)
        events = events.where(event_type: v5_params[:type]) if v5_params[:type]
        events = events.where(resource_type: v5_params[:resource_type]) if v5_params[:resource_type]
        events = events.where(resource_public_id: v5_params[:resource_id]) if v5_params[:resource_id]
        events
      end

      # Keeps the events about records the caller may see now.
      def visible(events)
        records = events.group_by(&:subject_type).flat_map do |type, group|
          type.constantize.where(id: group.map(&:subject_id)).map { |record| [[type, record.id], record] }
        end.to_h
        ActiveRecord::Associations::Preloader.new(records: events, associations: :event).call

        events.select do |event|
          record = records[[event.subject_type, event.subject_id]]
          record ? may_see?(record, event.rule&.to_sym || :api_show?) : may_see?(event, :show_deleted?)
        end
      end

      def report_lag(newest)
        Appsignal.set_gauge("v5_events_lag_seconds", newest ? (Time.current - newest.created_at).round : 0)
      end

    end
  end
end
