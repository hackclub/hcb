# frozen_string_literal: true

# Gems that cost tests time just by being loaded:
# - poppler (about 0.5 s) and yellow_pages (about 0.15 s, it parses its
#   merchant list on require) are the slowest gems to load.
# - awesome_print wraps Class#instance_methods, which Rails and rspec-mocks
#   call all the time, to extend every array it returns.
# Tests load them on first use, so a test process that never needs one skips
# its cost. Every other environment loads them at boot, as before.
if Rails.env.test?
  Object.autoload(:Poppler, "poppler")
  Object.autoload(:YellowPages, "yellow_pages")

  module Kernel
    # Replaced by awesome_print's own `ap` once it loads.
    def ap(...)
      require "awesome_print"
      ap(...)
    end
    module_function :ap
  end
else
  require "poppler"
  require "yellow_pages"
  require "awesome_print"
end
