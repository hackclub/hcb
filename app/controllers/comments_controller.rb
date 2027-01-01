# frozen_string_literal: true

class CommentsController < ApplicationController
  before_action :set_comment, only: [:edit, :update, :destroy]
  before_action :set_commentable, except: [:edit, :update, :destroy]

  def new
    authorize! @commentable
    @comment = @commentable.comments.new
  end

  def create
    @comment = @commentable.comments.build(comment_params)
    @comment.user = current_user

    authorize! @comment

    if @comment.save
      flash[:success] = "Comment created."
      # Use return_to param if provided, otherwise fall back to the commentable
      # url_from validates the URL is internal to prevent open redirect vulnerabilities
      redirect_back_or_to url_from(params[:comment][:return_to]) || @commentable
    elsif turbo_frame_request?
      # The new page has no matching frame, so surface the errors in the frame's flash instead
      flash[:error] = @comment.errors.full_messages.to_sentence
      redirect_back_or_to url_from(params[:comment][:return_to]) || @commentable
    else
      respond_to do |format|
        # Rendering the new page here would replace the page the comment was
        # written on, so only fill in the form's errors.
        format.turbo_stream do
          render turbo_stream: turbo_stream.update(helpers.dom_id(@form_commentable, :comment_errors), helpers.form_errors(@comment, "comment")), status: :unprocessable_content
        end
        format.html { render :new, status: :unprocessable_content }
      end
    end
  end

  def edit
    @commentable = @comment.commentable
    @event = case @commentable
             when Event then @commentable
             when Ledger::Item then @commentable.primary_ledger&.event
             else @commentable.event
             end

    authorize! @comment
  end

  def update
    authorize! @comment

    @comment.assign_attributes(comment_update_params)

    authorize! @comment, to: :set_admin_only? if @comment.admin_only_changed?

    if @comment.save
      flash[:success] = "Comment updated"
      # @commentable is not guaranteed to have a #show,
      # but all commentables effectively have a #show
      # because that's the only place comments show up as a list.
      redirect_to @comment.commentable.is_a?(Event) ? edit_event_path(@comment.commentable, tab: :admin) : @comment.commentable
    else
      @commentable = @comment.commentable
      render :edit, status: :unprocessable_content
    end
  end

  def destroy
    authorize! @comment
    commentable = @comment.commentable
    @comment.destroy!

    respond_to do |format|
      format.turbo_stream do
        streams = [
          turbo_stream.replace(
            "comments",
            partial: "comments/list",
            locals: {
              comments: commentable.all_comments,
              show_blankslate: commentable.all_comments.empty?
            }
          )
        ]

        # Update the comment count on the item's ledger row, if it's behind the
        # popover. Comments shared with the other side of a transfer live on the
        # transfer and don't refresh the item's count yet, so there's nothing
        # to stream for them.
        ledger_item = case commentable
                      when Ledger::Item then commentable
                      when HcbCode then commentable.ledger_item
                      end
        if ledger_item.present?
          streams << turbo_stream.replace_all(".#{helpers.dom_id(ledger_item, :badges)}", partial: "ledger/items/badges", locals: { item: ledger_item })
        end

        render turbo_stream: streams
      end

      format.any { redirect_back_or_to commentable }
    end
  end

  private

  def comment_params
    params.require(:comment).permit(:content, :file, :admin_only)
  end

  # Attachments can't be changed once a comment is posted (same as the v4 API)
  def comment_update_params
    params.require(:comment).permit(:content, :admin_only)
  end

  COMMENTABLE_TYPE_MAP = [AchTransfer, Disbursement, EmburseCardRequest, EmburseTransaction,
                          EmburseTransfer, Event, GSuite, HcbCode, Api::Models::CardCharge,
                          OrganizerPositionDeletionRequest, User, Reimbursement::Report, CardGrant,
                          Ledger::Item, Payment, Payroll::Invoice].index_by(&:to_s).freeze

  # Given a route "/transactions/25/comments", this method sets @commentable to
  # Transaction with ID 25
  def set_commentable
    resource = params[:comment][:commentable_type] || request.path.split("/")[1]
    id =       params[:comment][:commentable_id]   || request.path.split("/")[2]

    klass = COMMENTABLE_TYPE_MAP[resource.singularize.classify]
    @commentable = klass.find(id)

    # A transaction's comments live on its ledger item (#14105)
    @commentable = @commentable.ledger_item || @commentable if @commentable.is_a?(HcbCode)

    # The record the form was shown for, which its errors' id is based on
    @form_commentable = @commentable

    # On a transfer between two organizations, the form can share the comment
    # with the other side, which puts it on the transfer itself.
    if params.dig(:comment, :comment_target) == "shared" && @commentable.shared_commentable?
      @commentable = @commentable.shared_commentable
    end
  end

  def set_comment
    @comment = Comment.find(params[:id] || params[:comment_id])
  end

end
