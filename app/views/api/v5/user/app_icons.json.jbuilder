# frozen_string_literal: true

json.object "app_icons"
@icons.each { |name, earned| json.set! name, earned }
