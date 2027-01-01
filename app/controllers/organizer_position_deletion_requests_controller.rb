# frozen_string_literal: true

class OrganizerPositionDeletionRequestsController < ApplicationController
  include SetEvent
  before_action :set_opdr, only: [:show, :close, :open, :assign, :unassign]

  # With the admin redesign, the OPDR list and a request render inside the
  # admin shell; otherwise they keep the regular app layout.
  ADMIN_SHELL_ACTIONS = %w[index show].freeze

  layout :opdr_layout
  before_action :set_admin_sidebar_variant, only: ADMIN_SHELL_ACTIONS

  def index
    authorize! OrganizerPositionDeletionRequest
    @opdrs = OrganizerPositionDeletionRequest
             .order(Arel.sql("closed_at IS NULL DESC")) # Place open requests at the top
             .order(created_at: :desc)
             .includes(:submitted_by, organizer_position: :event)
             .page(params[:page])
  end

  def show
    authorize! @opdr, to: :review?

    @commentable = @opdr
    @comments = @commentable.comments
  end

  def new
    if params[:event_id].nil?
      @op = OrganizerPosition.find(params[:organizer_position_id])
      authorize! @op, to: :can_request_removal?
      return redirect_to new_event_organizer_position_remove_path(event_id: @op.event.slug, organizer_position_id: @op.user.slug)
    else
      set_event
    end

    begin
      @user = User.friendly.find(params[:organizer_position_id])
      @op = OrganizerPosition.find_by!(event: @event, user: @user)
    rescue ActiveRecord::RecordNotFound
      @op = OrganizerPosition.find_by!(event: @event, id: params[:organizer_position_id])
    end

    @event = @op.event
    @opdr = OrganizerPositionDeletionRequest.new(organizer_position: @op)
    @target = @op.user

    authorize! @op, to: :can_request_removal?
    return redirect_to_team_with_open_request if blocked_by_open_request?

    authorize! @opdr
  end

  def create
    attributes = filtered_params
    attributes[:submitted_by] = current_user
    @opdr = OrganizerPositionDeletionRequest.new(attributes)
    @op = @opdr.organizer_position
    @target = @op.user
    @event = @op.event

    authorize! @op, to: :can_request_removal?
    return redirect_to_team_with_open_request if blocked_by_open_request?

    authorize! @opdr

    if @opdr.save
      flash[:success] = "Removal request submitted. We’ll be in touch shortly."
      redirect_to event_team_path(@event)
    else
      render :new, status: :unprocessable_content
    end
  end

  def close
    authorize! OrganizerPositionDeletionRequest
    @opdr.close current_user
    flash[:success] = "Removal request closed."
    redirect_to organizer_position_deletion_requests_path
  end

  def open
    authorize! OrganizerPositionDeletionRequest
    @opdr.open
    flash[:success] = "Removal request re-opened."
    redirect_to @opdr
  end

  def assign
    authorize! @opdr
    @opdr.update!(assignee: current_user)
    flash[:success] = "OPDR assigned to you."
    redirect_to @opdr
  end

  def unassign
    authorize! @opdr
    @opdr.update!(assignee: nil)
    flash[:success] = "OPDR unassigned."
    redirect_to @opdr
  end

  private

  def set_opdr
    id = params[:organizer_position_deletion_request_id] || params[:id]
    @opdr = OrganizerPositionDeletionRequest.find(id)
    @event = @opdr.organizer_position.event
  end

  # Admins can still file another request.
  def blocked_by_open_request?
    @op.organizer_position_deletion_requests.not_closed.exists? && !allowed_to?(:create?, @opdr)
  end

  def redirect_to_team_with_open_request
    flash[:info] = "There’s already an open removal request for #{@target.name}. We’ll be in touch shortly."
    redirect_to event_team_path(@event)
  end

  def filtered_params
    params.require(:organizer_position_deletion_request).permit(:organizer_position_id, :reason, :subject_emails_should_be_forwarded)
  end

  def admin_redesign?
    return @admin_redesign if defined?(@admin_redesign)

    @admin_redesign = Admin::SidebarLayout.enabled_for?(current_user)
  end

  def opdr_layout
    return "application" unless action_name.in?(ADMIN_SHELL_ACTIONS) && admin_redesign?

    # A request opened in the OPDR table's popover only needs its frame.
    action_name == "show" && turbo_frame_request? ? false : "admin"
  end

  def set_admin_sidebar_variant
    request.variant = :sidebar if admin_redesign?
  end

end
