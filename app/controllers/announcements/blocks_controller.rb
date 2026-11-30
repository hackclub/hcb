# frozen_string_literal: true

module Announcements
  class BlocksController < ApplicationController
    before_action :set_block, except: :create

    def create
      block = Announcement::Block.new(block_params.merge(parameters: JSON.parse(params[:parameters])))

      authorize block, policy_class: Announcement::BlockPolicy

      unless block.save
        return render json: { errors: block.errors.map(&:full_message) }, status: :bad_request
      end

      render json: { id: block.id, html: block.render }
    end

    def show
      authorize @block, policy_class: Announcement::BlockPolicy

      render json: { id: @block.id, html: @block.render }
    end

    def edit
      authorize @block, policy_class: Announcement::BlockPolicy

      respond_to do |format|
        # Drops the copy a previous edit left in <body>, which would share its ids
        format.turbo_stream do
          render turbo_stream: [
            turbo_stream.remove(helpers.dom_id(@block, :edit)),
            turbo_stream.append_all("body", template: @block.modal, locals: { block: @block })
          ]
        end
        # Opened in a new tab, say: the block is edited from its announcement
        format.html { redirect_to announcement_path(@block.announcement) }
      end
    end

    def update
      authorize @block, policy_class: Announcement::BlockPolicy

      unless @block.update(parameters: JSON.parse(params[:parameters]))
        return render json: { errors: @block.errors.map(&:full_message) }, status: :bad_request
      end

      render turbo_stream: turbo_stream.replace("block_#{@block.id}", partial: @block.partial, locals: @block.locals)
    end

    private

    def set_block
      @block = Announcement::Block.find(params[:id])
    end

    def block_params
      params.permit(:type, :announcement_id)
    end

  end

end
