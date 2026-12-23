# frozen_string_literal: true

class OrganizerPositionInvite
  class RequestsController < ApplicationController
    before_action :set_request, except: :create

    def create
      link = OrganizerPositionInvite::Link.find_by_hashid!(params[:link_id])
      authorize! @request = OrganizerPositionInvite::Request.build(requester: current_user, link:)

      @request.save!

      flash[:success] = "Your request has been submitted and is pending approval."
      redirect_to root_path
    end

    def approve
      authorize! @request

      link = @request.link
      role = params[:role] || "reader"

      if role == "owner"
        flash[:error] = "If you'd like to invite an owner, send them a direct invite."
        redirect_back_or_to event_team_path(link.event)
        return
      end

      enable_spending_controls = (params[:enable_controls] == "true") && %w[manager owner].exclude?(role)
      initial_control_allowance_amount = params[:initial_control_allowance_amount]

      service = OrganizerPositionInviteService::Create.new(event: link.event, sender: current_user, user_email: @request.requester.email, role:, enable_spending_controls:, initial_control_allowance_amount:, invite_request: @request)

      @invite = service.model

      if service.run
        # Auto-accept when the requester is already verified (existing
        # behavior). Unverified requesters get the OPI delivered via the
        # OPI's `after_create_commit` so they can verify + accept on their
        # own — that's the verification gate enforced at OPI#accept.
        ActiveRecord::Base.transaction do
          @request.approve!
          @invite.accept if @invite.user.verified?
        end
      else
        flash[:error] = service.model.errors.full_messages.to_sentence
      end
      redirect_back_or_to event_team_path(link.event)
    end

    def deny
      authorize! @request

      @request.deny!
      redirect_back_or_to event_team_path(@request.link.event)
    end

    private

    def set_request
      @request = OrganizerPositionInvite::Request.find_by_hashid!(params[:id])
    end

  end

end
