# frozen_string_literal: true

class Announcement
  class Block
    # Also checks start_date, which every block with an end date has (some
    # leave it blank for "from the beginning")
    module HasEndDate
      extend ActiveSupport::Concern

      DATE_FORMAT = /\A\d{4}-\d{1,2}-\d{1,2}\z/

      included do
        # Runs on update too, so a blank end is never stored and read later as a moving "today"
        before_validation :default_end_date
        validate :dates_are_valid
      end

      def end_date_param
        # Blocks saved before end dates were filled in can still have a blank one
        self.parameters["end_date"].present? ? DateTime.parse(self.parameters["end_date"]) : Date.current.to_datetime
      end

      private

      def default_end_date
        self.parameters ||= {}
        @end_date_defaulted = self.parameters["end_date"].blank?
        self.parameters["end_date"] = Date.current.iso8601 if @end_date_defaulted
      end

      def dates_are_valid
        dates = %w[start_date end_date].index_with do |key|
          value = self.parameters[key]
          next if value.blank?

          date = (Date.strptime(value, "%Y-%m-%d") if value.is_a?(String) && value.match?(DATE_FORMAT))
          errors.add(:base, "#{key.humanize} must be a date like YYYY-MM-DD") unless date
          # Stored zero-padded, as the edit modal shows it
          self.parameters[key] = date.iso8601 if date
          date
        rescue Date::Error
          errors.add(:base, "#{key.humanize} must be a real date")
          nil
        end

        if dates["start_date"] && dates["end_date"] && dates["start_date"] > dates["end_date"]
          # A blank end is today (see default_end_date), so a future start needs one picked
          errors.add(:base, @end_date_defaulted ? "Pick an end date: a blank one means today, which is before the start date" : "Start date must be on or before the end date")
        end
      end
    end

  end

end
