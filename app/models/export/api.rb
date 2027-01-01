# frozen_string_literal: true

# A file someone asked for through the v5 API. A job makes it and keeps it here
# instead of emailing it.
class Export
  class Api < Export
    belongs_to :api_authorization
    belongs_to :event, optional: true

    after_initialize -> { self.status ||= :processing }, if: :new_record?

    def async? = true
    def label = api_type.humanize
    def filename = file.filename.to_s

  end

end
