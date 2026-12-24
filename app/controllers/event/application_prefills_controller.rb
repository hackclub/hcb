# frozen_string_literal: true

class Event
  class ApplicationPrefillsController < ApplicationController
    skip_before_action :signed_in_user, only: [:guide, :show]
    skip_before_action :redirect_to_onboarding
    skip_verify_authorized only: [:guide, :show]

    layout "apply"

    PROJECT_FIELDS = %i[name description website_url political_description previously_applied].freeze
    ADULT_FIELDS = %i[planning_duration team_size annual_budget committed_amount funding_source].freeze
    FIELDS = [:draft, :teen_led, *PROJECT_FIELDS, *ADULT_FIELDS].freeze

    def guide
      render formats: [:text], content_type: "text/plain", layout: false
    end

    def show
      # Keep the link fragment out of analytics, referrers and the login return URL.
      no_store
      response.headers["Referrer-Policy"] = "same-origin"
      unless signed_in?
        @resume = SecureRandom.hex(16)
        @sign_in_url = auth_users_path(return_to: prefill_applications_path(resume: @resume), purpose: "application", require_reload: true)
      end
      render layout: false
    end

    def preview
      no_store
      load_project
    end

    def create
      load_project
      raise ActionController::BadRequest if @application.new_record? && @application.teen_led.nil?

      @application.save!
      redirect_to personal_info_application_path(@application), status: :see_other
    end

    private

    def load_project
      fields = params.expect(application_prefill: FIELDS)
      @application = if fields[:draft].present?
                       current_user.applications.not_archived.draft.find_by_hashid!(fields[:draft])
                     else
                       age_group = params[:change_age] || fields[:teen_led]
                       current_user.applications.build(teen_led: age_group.in?(%w[true false]) ? age_group : nil)
                     end
      authorize! @application, to: @application.persisted? ? :update? : :create?

      attributes = fields.slice(*PROJECT_FIELDS)
      unless @application.teen_led?
        attributes.merge!(fields.slice(*ADULT_FIELDS))
        attributes[:funding_source] = nil if attributes.key?(:committed_amount) && !attributes[:committed_amount].to_f.positive?
      end
      @application.assign_attributes(attributes)
    end

  end

end
