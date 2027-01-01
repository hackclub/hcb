# frozen_string_literal: true

# The standard way to show a date or time in HCB.
#
#   format_date(transaction.date)     # => "Dec 2, 2026", hover: "Wednesday, December 2, 2026"
#   format_date(payout.created_at)    # => "Dec 2, 2026", hover: "Wednesday, December 2, 2026 at 3:04pm PST"
#   format_datetime(check.created_at) # => "Dec 2, 2026, 3:04 PM", hover: same as above
#   format_short_date(ach.created_at) # => "Dec 2", or "Dec 2, 2025" if it's not from this year
#
# Times are converted to the viewer's time zone by local-time in the browser, which also fills in
# the tooltip. Calendar dates (`Date`) have no time zone, so they're rendered as-is; converting
# them would show the previous day to anyone west of UTC.
module DateFormatHelper
  include LocalTimeHelper

  DATE_FORMAT = "%b %-d, %Y"
  SHORT_DATE_FORMAT = "%b %-d"
  DATETIME_FORMAT = "%b %-d, %Y, %-l:%M %p"
  DATE_TOOLTIP_FORMAT = "%A, %B %-d, %Y"

  def format_date(value, tooltip: :n, **options)
    format_temporal(value, DATE_FORMAT, tooltip:, **options)
  end

  def format_datetime(value, tooltip: :n, **options)
    # A calendar date has no time of day to show, even if asked for one
    format = value.instance_of?(Date) ? DATE_FORMAT : DATETIME_FORMAT
    format_temporal(value, format, tooltip:, **options)
  end

  # For tight spaces, like the line under a table row's title on phones. There's no tooltip by
  # default, so tapping the date still opens the row.
  def format_short_date(value, tooltip: false, **options)
    format = value&.year == Time.current.year ? SHORT_DATE_FORMAT : DATE_FORMAT
    format_temporal(value, format, tooltip:, **options)
  end

  private

  def format_temporal(value, format, tooltip:, **options)
    if value.nil?
      Rails.error.unexpected "Hey! date is nil here"
      return nil
    end

    options[:class] = [options[:class], ("tooltipped tooltipped--#{tooltip}" if tooltip)].compact.join(" ").presence

    if value.instance_of?(Date)
      options[:"aria-label"] ||= value.strftime(DATE_TOOLTIP_FORMAT) if tooltip
      time_tag value, value.strftime(format), **options
    else
      # local-time sets the `title` to the full localized date and time, which
      # becomes the tooltip on hover (see ui.js)
      local_time value, format:, **options
    end
  end
end
