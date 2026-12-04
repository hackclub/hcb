# frozen_string_literal: true

module Api
  module V4
    class BlazerQueriesController < ApplicationController
      before_action :require_blazer_access!
      before_action :set_query

      def show
      end

      require_oauth2_scope "admin:blazer:read", :show

      def run
        statement = @query.statement_object
        raise ArgumentError, "Cohort analysis queries can't be run through the API" if statement.cohort_analysis?

        # Mirrors Blazer::BaseController#process_vars: data source defaults
        # first, then the caller's values, and every variable must be present.
        variables = statement.data_source.variable_defaults.merge(variable_params(statement))
        missing = statement.variables - variables.keys
        raise ArgumentError, "Missing variables: #{missing.join(", ")}" if missing.any?

        statement.add_values(variables)
        @result = Blazer::RunStatement.new.perform(statement, user: current_user, query: @query)

        if @result.error
          render json: { error: "query_error", messages: [@result.error] }, status: :unprocessable_content
        end
      end

      require_oauth2_scope "admin:blazer:read", :run

      private

      def admin_scope_resource
        :blazer
      end

      # Unlike other `admin:<resource>:read` scopes, the blanket `admin:read`
      # scope does NOT grant Blazer access: running saved SQL against the whole
      # database is a bigger capability than `admin:read`, so a token has to ask
      # for `admin:blazer:read` explicitly. `can_admin?(:read)` still does the
      # auditor role and "pretend not to be an admin" handling.
      def require_blazer_access!
        skip_authorization
        has_scope = current_token.scopes.include?("admin:blazer:read")
        raise Pundit::NotAuthorizedError unless has_scope && can_admin?(:read)
      end

      def set_query
        @query = Blazer::Query.find(params[:id])
      end

      # Returns the caller's values for the statement's variables as strings
      # (Blazer casts them itself). A null value counts as missing, the same as
      # in the Blazer UI; arrays and objects are rejected.
      def variable_params(statement)
        raw = params[:variables]
        return {} if raw.nil?
        raise ArgumentError, "variables must be an object" unless raw.is_a?(ActionController::Parameters)

        statement.variables.each_with_object({}) do |name, values|
          value = raw[name]
          next if value.nil?
          unless value.is_a?(String) || value.is_a?(Numeric) || value == true || value == false
            raise ArgumentError, "Variable #{name} must be a string, number or boolean"
          end

          values[name] = value.to_s
        end
      end

    end
  end
end
