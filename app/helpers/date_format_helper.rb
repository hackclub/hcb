# frozen_string_literal: true

# The standard way to show a date or time in HCB.
#
#   format_date(transaction.date)     # => "Dec 2, 2026", hover: "Wednesday, December 2, 2026"
#   format_date(payout.created_at)    # => "Dec 2, 2026", hover: "Wednesday, December 2, 2026 at 3:04pm PST"
#   format_datetime(check.created_at) # => "Dec 2, 2026, 3:04 PM", hover: same as above
#
# Times are converted to the viewer's time zone by local-time in the browser, which also fills in
# the tooltip. Calendar dates (`Date`) have no time zone, so they're rendered as-is; converting
# them would show the previous day to anyone west of UTC.
module DateFormatHelper
  include LocalTimeHelper

  DATE_FORMAT = "%b %-d, %Y"
  DATETIME_FORMAT = "%b %-d, %Y, %-l:%M %p"
  DATE_TOOLTIP_FORMAT = "%A, %B %-d, %Y"

  def format_date(value, tooltip: :n, **options)
    format_temporal(value, DATE_FORMAT, tooltip:, **options)
  end

  def format_datetime(value, tooltip: :n, **options)
    format_temporal(value, DATETIME_FORMAT, tooltip:, **options)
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
      # A calendar date has no time of day to show, even if asked for one
      time_tag value, value.strftime(DATE_FORMAT), **options
    else
      # local-time sets the `title` to the full localized date and time, which
      # becomes the tooltip on hover (see ui.js)
      local_time value, format:, **options
    end
  end
end
