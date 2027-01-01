# frozen_string_literal: true

module Api
  module V5
    class ExportsController < ApplicationController
      operation :index, "exports.list", scope: "exports:write", paginated: true, organization: :none
      operation :show, "exports.retrieve", scope: "exports:write", organization: :none
      operation :create, "exports.create", scope: "exports:write", confirmation: :none, rate: :export, organization: :none

      def index
        exports = v5_scope(Export::Api.all)
        exports = exports.where(status: v5_params[:status]) if v5_params[:status]
        @exports = paginate(exports.with_attached_file.includes(:event))
      end

      def show
        @export = load!(Export::Api)
        render :show
      end

      def create
        @export.save!
        @type.job.perform_later(@export)
        emit_location api_v5_export_url(@export.public_id)
        render :show, status: :created
      end

      private

      def prepare_create
        @type = Exports.find(v5_params[:type])
        raise Api::V5::Error.invalid_request("type isn't a kind of export.", param: "type") if @type.nil?
        raise Api::V5::Error.insufficient_scope(@type.read_scope) unless api_access.scope?(@type.read_scope)
        raise Api::V5::Error.invalid_request("format must be one of: #{@type.formats.join(", ")}.", param: "format") unless @type.formats.include?(v5_params[:format])

        organization = find_visible!(Event, v5_params[:organization_id], param: "organization_id") if v5_params[:organization_id]
        acts_on(organization) if organization
        authorize_action!(organization, to: @type.rule) if @type.rule && organization

        @export = Export::Api.new(requested_by: current_user, api_authorization: current_authorization, event: organization,
                                  api_type: @type.name, format: v5_params[:format], parameters: filters)
        authorize_action!(@export)
      end

      # The matching list's filters, checked the way the list checks them.
      def filters
        sent = body_params["filters"] || {}
        parameters = @type.parameters
        schema = {
          "type" => "object", "additionalProperties" => false, "required" => parameters.select { |parameter| parameter["required"] }.pluck("name") - ["organization_id"],
          "properties" => parameters.to_h { |parameter| [parameter["name"], parameter["schema"]] }.except("organization_id")
        }
        problems = SchemaValidator.problems(schema, sent)
        raise Api::V5::Error.invalid_request_entries(problems.map { |problem| problem.merge(param: ["filters", problem[:param]].compact.join(".")) }) if problems.any?

        sent.merge({ "organization_id" => v5_params[:organization_id] }.compact)
      end

    end
  end
end
