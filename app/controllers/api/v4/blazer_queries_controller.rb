# frozen_string_literal: true

module Api
  module V4
    class BlazerQueriesController < ApplicationController
      # Runs a saved Blazer query. The token must carry `admin:blazer` (or the
      # blanket `admin:read`) AND the user must be an auditor (auditors, admins, superadmins).
      def run
        skip_authorization # gated by the scope + role check below, not a Pundit policy
        has_scope = current_token.scopes.include?("admin:blazer") || current_token.scopes.include?("admin:read")
        raise Pundit::NotAuthorizedError unless has_scope && current_user.auditor?(override_pretend: true)

        query = Blazer::Query.find(params[:id])
        statement = query.statement_object
        raise ArgumentError, "Cohort analysis queries can't be run through the API" if statement.cohort_analysis?

        # Same defaults and "every variable must be present" rule as the Blazer UI
        variables = statement.data_source.variable_defaults.merge(
          params.fetch(:variables, {}).permit(*statement.variables).to_h.transform_values(&:to_s)
        )
        missing = statement.variables - variables.keys
        raise ArgumentError, "Missing variables: #{missing.join(", ")}" if missing.any?

        statement.add_values(variables)
        result = Blazer::RunStatement.new.perform(statement, user: current_user, query:)

        if result.error
          return render json: { error: "query_error", messages: [result.error] }, status: :unprocessable_entity
        end

        render json: {
          object: "blazer_result",
          query: { id: query.id, name: query.name },
          columns: result.columns,
          rows: result.rows,
          cached_at: result.cached_at
        }
      end

      require_oauth2_scope "admin:blazer", :run

    end
  end
end
