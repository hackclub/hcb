# frozen_string_literal: true

# A file someone asked for through the v5 API. A job makes it and keeps it here
# instead of emailing it.
class Export
  class Api < Export
    belongs_to :api_authorization
    belongs_to :event, class_name: "::Event", optional: true

    attribute :status, default: "processing"

    def async? = true
    def label = api_type.humanize
    def filename = file.filename.to_s

  end

end
