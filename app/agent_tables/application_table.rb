# frozen_string_literal: true

# Base class for the tables in the agents database, one class per table.
# See README.md in this directory.
class ApplicationTable < AgentDb::Table
  class << self
    def inherited(subclass)
      super
      subclass.extend(Helpers)
    end

  end

  # For column blocks.
  module Helpers
    def urls = Rails.application.routes.url_helpers

    # A record's public ID from its database ID, without loading the record.
    def public_id_of(model, id)
      id && "#{model.get_public_id_prefix}_#{model.encode_id(id)}"
    end
  end

end
