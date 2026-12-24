# frozen_string_literal: true

class Event
  class ApplicationPrefillsController < ApplicationController
    skip_before_action :signed_in_user, only: [:guide, :show, :preview]
    skip_before_action :redirect_to_onboarding
    skip_verify_authorized only: [:guide, :show]

    layout "apply"

    PROJECT_FIELDS = %i[name description website_url political_description previously_applied
                        planning_duration team_size annual_budget committed_amount funding_source].freeze
    FIELDS = [:draft, :teen_led, *PROJECT_FIELDS].freeze

    def guide
      response.delete_header("X-Robots-Tag")
      render formats: [:text], content_type: "text/plain", layout: false
    end

    def show
      # Keep the link fragment out of analytics, referrers and the login return URL.
      no_store
      prepare_sign_in unless signed_in?
      render layout: false
    end

    def preview
      no_store
      load_project
      prepare_sign_in unless signed_in?
    end

    def create
      load_project

      @application.ai_assisted = true
      @application.save!
      redirect_to personal_info_application_path(@application), status: :see_other
    end

    private

    def load_project
      fields = params.expect(application_prefill: FIELDS)
      raise ActionController::BadRequest if fields.fetch(:teen_led, "false") != "false"

      if fields[:draft].present?
        # Anonymous previews must never load data from a saved application.
        raise ActiveRecord::RecordNotFound unless signed_in?

        @application = current_user.applications.not_archived.draft.where(teen_led: false).find_by_hashid!(fields[:draft])
        authorize! @application, to: :update?
      else
        raise ActionController::BadRequest unless fields[:teen_led] == "false"

        @application = Event::Application.new(user: current_user, teen_led: false)
        signed_in? ? authorize!(@application, to: :create?) : skip_verify_authorized!
      end

      @application.assign_attributes(fields.slice(*PROJECT_FIELDS))
      @application.funding_source = nil unless @application.committed_amount&.positive?
    end

    def prepare_sign_in
      @resume = SecureRandom.hex(16)
      @sign_in_url = auth_users_path(return_to: prefill_applications_path(resume: @resume), purpose: "application", require_reload: true)
    end

  end

end
