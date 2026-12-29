# frozen_string_literal: true

module AdminMcp
  class RecordsController < BaseController
    def show
      # Authenticate the person opening the citation independently. A link grants no access.
      context = AdminMcpService::Context.new(user: current_user, token: nil, connection: Connection.new(user: current_user))
      result = AdminMcpService::QueryEngine.new(context:).execute_fetch(
        "resource" => params[:resource], "id" => params[:id], "lens" => "detail"
      )
      @record = result.fetch(:record) { raise ActiveRecord::RecordNotFound }
    rescue AdminMcpService::Errors::BaseError
      raise ActiveRecord::RecordNotFound
    end

  end
end
