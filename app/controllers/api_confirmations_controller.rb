# frozen_string_literal: true

# Where someone approves or refuses what an AI app wants to do as them.
# Approving doesn't do it: the app then sends its request again.
class ApiConfirmationsController < ApplicationController
  before_action :set_confirmation

  def show
    data = @confirmation.request_data
    @operation = Api::V5::OperationRegistry.fetch(@confirmation.operation_id)
    @context = data.fetch(:context)
    @parameters = data.values_at(:path, :query, :body).reduce(:merge)
  end

  def approve = answer(:approved, "Approved. Go back to your AI app and tell it to continue.")
  def deny = answer(:denied, "Refused. Nothing was changed.")

  private

  def set_confirmation
    @confirmation = ApiConfirmation.find_by_public_id!(params[:id])
    begin
      authorize! @confirmation, to: :approve?
    rescue Authz::NotAuthorized
      # Someone else's doesn't exist, as far as anyone can tell. Without a cause,
      # because Rails would handle that instead
      raise ActiveRecord::RecordNotFound, cause: nil
    end
  end

  def answer(status, message)
    if @confirmation.answer!(status, session: current_session)
      flash[:success] = message
    else
      flash[:error] = "This was already answered, or it ran out."
    end

    redirect_to api_confirmation_path(@confirmation.public_id)
  end

end
