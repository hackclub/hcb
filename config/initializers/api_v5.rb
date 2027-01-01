# frozen_string_literal: true

Rails.application.configure do
  # A mistake in an operation's declaration, route or documentation stops the
  # app from starting
  config.after_initialize { Api::V5::OperationRegistry.all if Rails.application.config.eager_load }

  config.to_prepare do
    Api::V5::OperationRegistry.reset!
    Api::V5::Openapi::Loader.reset!
  end
end

# A table of spec/support/api/v5/fixture_resource.rb
ActiveSupport.on_load(:active_record) { ActiveRecord::SchemaDumper.ignore_tables << "api_v5_fixtures" } if Rails.env.test?
