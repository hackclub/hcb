# frozen_string_literal: true

# For models whose activities are logged by hand rather than through
# `tracked` callbacks. The activity goes to the record's `user` and its org.
#
# This runs after the change has already happened, so a failure is reported
# rather than raised; otherwise the caller would say the change failed.
module RecordsActivity
  extend ActiveSupport::Concern

  included do
    include PublicActivity::Model
  end

  def record_activity(action, owner:, parameters: {})
    return unless public_activity_enabled?

    Rails.error.handle do
      create_activity(key: "#{model_name.param_key}.#{action}", owner:, recipient: user, event_id:, parameters:)
    end
  end

end
