# frozen_string_literal: true

module Api
  module V4
    class CommentsController < ApplicationController
      def index
        @hcb_code = authorize! HcbCode.find_by_public_id!(params[:transaction_id]), to: :show?
        @comments = authorized_scope(@hcb_code.all_comments).includes(file_attachment: :blob, user: { profile_picture_attachment: :blob }).order(created_at: :asc)
      end

      require_oauth2_scope "comments:read", :index

      def create
        @hcb_code = HcbCode.find_by_public_id!(params[:transaction_id])

        admin_only = params[:admin_only] || false

        @comment = (@hcb_code.ledger_item || @hcb_code).comments.build(
          content: params[:content],
          user: current_user,
          admin_only: admin_only,
          file: params[:file],
          idempotency_key: request.headers["Idempotency-Key"]
        )

        authorize! @comment
        raise Authz::Forbidden if @comment.admin_only && !can_admin?(:write)

        raise ActiveRecord::RecordInvalid, @comment unless @comment.save_unless_duplicate

        # A retried request gets back the comment it already created
        if @comment.duplicate_of
          @comment = @comment.duplicate_of
          render "show", status: :ok
        else
          render "show", status: :created
        end
      end

      require_oauth2_scope "comments:write", :create

      def update
        @comment = Comment.find_by_public_id!(params[:id])
        authorize! @comment

        @comment.assign_attributes(params.permit(:content, :admin_only))

        authorize! @comment, to: :set_admin_only? if @comment.admin_only_changed?
        raise Authz::Forbidden if @comment.admin_only_changed? && !can_admin?(:write)

        @comment.save!

        render "show"
      end

      require_oauth2_scope "comments:write", :update

      def destroy
        @comment = Comment.find_by_public_id!(params[:id])
        authorize! @comment

        @comment.destroy!
        render json: { message: "Comment successfully deleted" }, status: :ok
      end

      require_oauth2_scope "comments:write", :destroy

      private

      def admin_scope_resource
        :comments
      end

    end
  end
end
