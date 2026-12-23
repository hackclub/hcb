# frozen_string_literal: true

class Event
  class ApplicationsController < ApplicationController
    before_action :set_application, except: [:apply, :new, :create, :index]
    before_action :prevent_access_after_submission, only: [:project_info, :personal_info, :review]
    before_action :prevent_access_if_archived, only: [:project_info, :personal_info, :review, :videos, :agreement, :sign_agreement]
    before_action :set_steps, only: [:show, :sign_agreement]
    after_action :record_pageview
    skip_before_action :signed_in_user, only: [:new, :apply, :create, :unsubscribe]
    skip_verify_authorized only: :create
    skip_before_action :redirect_to_onboarding

    layout "apply"

    after_action only: [:new, :apply] do
      # Allow indexing the public start page, and following /apply to it
      response.delete_header("X-Robots-Tag")
    end

    def index
      skip_verify_authorized!

      @applications = current_user.applications.active
      @referral_code = params[:ref]
    end

    def apply
      skip_verify_authorized!

      if signed_in? && current_user.applications.not_archived.draft.one?
        redirect_to application_path(current_user.applications.not_archived.draft.first)
      elsif signed_in? && current_user.applications.not_archived.any?
        redirect_to applications_path(ref: params[:ref])
      else
        redirect_to new_application_path(ref: params[:ref])
      end
    end

    def new
      skip_verify_authorized!

      @referral_code = params[:ref]
    end

    def show
      authorize! @application

      redirect_to sign_agreement_application_path(@application) if signing_next?
    end

    def sign_agreement
      authorize! @application

      redirect_to application_path(@application) unless signing_next?
    end

    def airtable
      authorize! @application

      if @application.airtable_url.present?
        redirect_to @application.airtable_url, allow_other_host: true
      else
        if @application.submitted_at.nil?
          flash[:error] = "This application has not been synced to Airtable yet."
        else
          flash[:error] = "Something went wrong. This application was not synced to Airtable."
        end
        redirect_to application_path(@application)
      end
    end

    def admin_approve
      authorize! @application

      @application.mark_approved!
      flash[:success] = "Application approved."

      if @application.teen_led?
        party = @application.contract.party :hcb
        # An admin may have signed for HCB before approving; a signed party can't change hands.
        party.update!(user: current_user) if party.pending?
        redirect_to contract_party_path(party)
      else
        redirect_to submission_application_path(@application)
      end
    end

    def admin_reject
      authorize! @application

      @application.mark_rejected!(
        params[:rejection_message],
        params[:rejection_reason]
      )

      flash[:success] = "Application rejected."
      redirect_back_or_to application_path(@application)
    end

    def admin_activate
      authorize! @application

      unless @application.approved?
        flash[:error] = "Approve this application before activating it."
        return redirect_back_or_to application_path(@application)
      end

      @application.activate_event!(tags: params[:tags], risk_level: params[:risk_level], point_of_contact: current_user)

      redirect_to event_path(@application.event), flash: { success: "Successfully activated #{@application.event.name}!" }
    end

    def submission
      authorize! @application
    end

    def create
      unless signed_in?
        return_to = start_applications_path(teen_led: params[:teen_led].presence, referral_code:)
        redirect_to auth_users_path(return_to:, require_reload: true, purpose: "application") and return
      end

      authorize!(@application = Event::Application.new(user: current_user, teen_led: params[:teen_led] == "true", referral_code:))
      @application.save!

      redirect_to project_info_application_path(@application)
    end

    def personal_info
      authorize! @application
    end

    def project_info
      authorize! @application
    end

    def videos
      authorize! @application
    end

    def agreement
      authorize! @application

      @contract = @application.contract
      @party = @contract&.party(:signee)

      # There's nothing to sign until the contract has been sent (teenagers get
      # it on submission, adults on approval) and it's gone once it's voided.
      if @party.nil?
        redirect_to application_path(@application)
        return
      end

      unless @application.videos_watched
        redirect_to videos_application_path(@application)
        return
      end
    end

    def mark_videos_watched
      authorize! @application

      @application.update!(videos_watched: true)

      redirect_to agreement_application_path(@application)
    end

    def review
      authorize! @application
    end

    def edit
      authorize! @application
    end

    def update
      @application.assign_attributes(application_params)

      authorize! @application

      @application.save!

      if user_params.present?
        success = @application.user.update(user_params)
        if params[:autosave] != "true" && !success
          render turbo_stream: turbo_stream.replace(:user_errors, partial: "event/applications/error", locals: { user: @application.user })
          return
        end
      end

      if params[:autosave] == "true"
        head :no_content
      else
        flash[:success] = "Changes saved." if params[:confirm] == "true"

        return_to = url_from(params[:return_to])
        if return_to.present?
          redirect_to return_to
        else
          redirect_back_or_to application_path(@application)
        end
      end
    end

    def submit
      authorize! @application

      begin
        @application.mark_submitted!
        confetti!
        redirect_to sign_agreement_application_path(@application)
      rescue AASM::InvalidTransition
        flash[:error] = "This application is not ready to submit. See the summary for what's missing."
        redirect_to review_application_path(@application)
      end
    end

    def unsubscribe
      skip_verify_authorized!

      if request.post?
        @application.archive! if @application.draft? && !@application.archived?
        redirect_to unsubscribe_application_path(params[:id])
      end
    end

    def archive
      authorize! @application

      @application.archive!
      flash[:success] = "Application archived"

      redirect_to applications_path
    end

    def unarchive
      authorize! @application

      @application.unarchive!
      flash[:success] = "Application unarchived"
      redirect_to application_path(@application)
    end

    def resend_to_cosigner
      authorize! @application

      new_cosigner_email = params[:event_application][:cosigner_email]&.strip

      if new_cosigner_email == @application.user.email
        flash[:error] = "You cannot use your own email as your parent's email"
      else
        @application.update!(cosigner_email: params[:event_application][:cosigner_email])

        # If the user resends to the same email, the after_save callback does not handle this
        unless @application.cosigner_email_previously_changed?
          @application.contract.party(:cosigner).notify
        end

        flash[:success] = "Resent agreement to parent"
      end

      redirect_back_or_to application_path(@application)
    end

    private

    # The `ref` from the landing page link. Only a plain string is accepted (a
    # nested param would raise when built into a URL), capped so it can't bloat
    # the login's return_to, and blank becomes nil.
    def referral_code
      code = params[:referral_code]
      code.strip.first(100).presence if code.is_a?(String)
    end

    def set_application
      @application = if action_name == "unsubscribe"
                       Application.find_signed(params[:id], purpose: :unsubscribe) || raise(ActiveRecord::RecordNotFound)
                     else
                       Application.find(params[:id])
                     end
    end

    def set_steps
      # Signees are redirected to these pages right after signing, so let's make sure we have updated data
      @application.contract&.party(:signee)&.sync_with_docuseal

      return if @application.draft?

      resigning = @application.contract&.reissue? || false

      contract_description = if @application.contract.nil?
                               "We'll send you our fiscal sponsorship agreement, which sets the terms and conditions of your usage of HCB."
                             elsif @application.contract.party(:cosigner)&.pending?
                               verb = resigning ? "resign" : "sign"
                               if @application.contract.party(:signee).signed?
                                 "Your parent or legal guardian (#{@application.cosigner_email}) needs to #{verb} the agreement before we can review your application."
                               else
                                 "You (#{@application.user.email}) and your parent or legal guardian (#{@application.cosigner_email}) need to #{verb} the agreement before we can review your application."
                               end
                             elsif @application.contract.party(:signee)&.pending?
                               if resigning
                                 "We found an issue with your signed agreement, so you'll need to resign it before we can finish reviewing your application."
                               else
                                 "You (#{@application.user.email}) need to sign the agreement before we can review your application."
                               end
                             else
                               "Our team will sign and finalize the contract soon."
                             end

      # Once the applicant (and cosigner, if any) have signed, there's nothing left for them to do, so
      # we consider this step done even if HCB Operations hasn't countersigned yet.
      contract_signed = @application.contract&.parties&.not_hcb&.all?(&:signed?) || false
      contract_step = {
        label: "Sign agreement",
        shorthand: "Sign",
        name: "Sign the Fiscal Sponsorship Agreement",
        description: contract_description,
        completed: contract_signed
      }

      @steps = []
      @steps << { label: "Submit application", shorthand: "Submit", completed: true }
      @steps << contract_step if @application.teen_led?
      @steps << {
        label: "Await review",
        shorthand: "Review",
        name: "Wait for a response from the HCB team",
        description: "Our team will review your application and respond within #{helpers.pluralize(@application.response_business_days, "business day")}. You'll hear back soon with our decision.",
        completed: @application.approved? && (contract_signed || !@application.teen_led?)
      }
      @steps << contract_step unless @application.teen_led?
      @steps << {
        label: "Start spending",
        shorthand: "Spend",
        name: @application.event.present? ? "Start spending!" : "We're finalizing your organization",
        description: if @application.event.present?
                       "You'll have access to your organization to begin raising and spending money."
                     else
                       "Your agreement is fully signed. We're finishing up the last few steps to activate your organization, and you'll get an email as soon as it's ready."
                     end,
        completed: false
      }

      @current_step = @steps.find { |step| !step[:completed] }
    end

    # Signing the agreement lives on its own page, so `show` and `sign_agreement`
    # bounce to each other depending on which step the applicant is on.
    def signing_next?
      return false if @application.archived? || @application.rejected?

      @current_step.present? && @current_step[:label] == "Sign agreement"
    end

    def application_params
      params.require(:event_application).permit(:name, :description, :political_description, :website_url, :address_line1, :address_line2, :address_city, :address_state, :address_postal_code, :address_country, :referrer, :referral_code, :accessibility_notes, :cosigner_email, :teen_led, :annual_budget, :committed_amount, :planning_duration, :team_size, :funding_source, :previously_applied)
    end

    def user_params
      params.require(:event_application).permit(:full_name, :preferred_name, :phone_number, :birthday)
    end

    def record_pageview
      if Event::Application.last_page_vieweds.keys.include?(action_name.to_s) && @application.user == current_user
        @application&.record_pageview(action_name.to_s)
      end
    end

    def prevent_access_after_submission
      unless @application.draft? || allowed_to?(:open_steps_in_any_state?, @application)
        redirect_to application_path(@application)
      end
    end

    def prevent_access_if_archived
      if @application.archived? && !allowed_to?(:open_steps_in_any_state?, @application)
        redirect_to application_path(@application)
      end
    end

  end

end
