# frozen_string_literal: true

class Ledger
  class ItemsController < ApplicationController
    before_action :set_item, except: [:show]

    def show
      @item = Ledger::Item.find_by_hashid!(params[:id])

      @reverse_receipt_id = params[:reverse]

      if params[:show_details] == "true" && @item.linked_object_type == "AchTransfer"
        # ahoy.track "ACH details shown", hcb_code_id: @hcb_code.id
        @show_ach_details = true
      end

      authorize @item

      if params[:frame]
        @frame = true
        render :show, layout: false
      else
        @frame = false
        render :show
      end
    rescue ActiveRecord::RecordNotFound
      # Maintain backward compatibility for old v1 transaction engine URLs. They
      # used to also live at `/transactions/*`
      if Transaction.with_deleted.where(id: params[:id]).exists? || CanonicalTransaction.where(id: params[:id]).exists?
        skip_authorization
        return redirect_to transaction_path(params[:id])
      end

      raise
    end

    def hcb
      authorize @item

      redirect_to hcb_code_path(@item.hcb_code)
    end

    def dispute
      authorize @item

      can_dispute, error_reason = Ledger::Item::CanDispute.new(ledger_item: @item).run

      if can_dispute
        redirect_to helpers.disputed_transactions_airtable_form_url(ledger_item: @item, user: current_user), allow_other_host: true
      else
        redirect_back fallback_location: @item, flash: { error: error_reason }
      end
    end

    def pin
      @event = @item.primary_ledger&.event

      authorize @item
      authorize @event

      if @item.primary_mapping&.pin
        flash[:success] = "Transaction pinned!"
      else
        flash[:error] = @item.primary_mapping&.errors&.full_messages&.to_sentence || "At the moment, this transaction can't be pinned."
      end

      redirect_back fallback_location: @event
    end

    def unpin
      @event = @item.primary_ledger&.event

      authorize @item
      authorize @event

      if @item.primary_mapping&.unpin
        flash[:success] = "Unpinned transaction from #{@event&.name}"
      else
        flash[:error] = "There was an error in unpinning this transaction."
        Rails.error.unexpected "There was an error in unpinning ledger item #{@item.hashid}"
      end

      redirect_back fallback_location: @event
    end

    def rename
      authorize @item

      memo = params.require(:ledger_item).permit(:memo)[:memo].presence
      @item.update_custom_memo!(memo)

      render partial: "ledger/items/memo/stream", locals: { item: @item }, formats: :turbo_stream
    end

    # The "+ Add tag" menu of a ledger row, loaded when it opens (see
    # ledger/items/_lazy_tag_menu_content). `create` says the page renders the
    # create_tag modal that the "Create tag" link opens; it grants nothing, as
    # TagPolicy#create? still decides whether the link shows.
    def tag_menu
      authorize @item, :toggle_tag?

      # toggle_tag? already needs an event, so this only spells that out
      @tag_event = @item.primary_event
      return head :not_found if @tag_event.nil?

      @can_create_tag = params[:create].present? && TagPolicy.new(current_user, @tag_event).create?

      render :tag_menu, layout: false
    rescue Pundit::NotAuthorizedError
      # Not the usual redirect with a flash: the menu would discard the page it
      # lands on, and the flash would wait for the next one. The menu says it
      # couldn't load instead (see lazy_frame_controller.js).
      head :forbidden
    end

    def toggle_tag
      tag = Tag.find_by_hashid!(params[:tag_id])
      @event = tag.event

      authorize tag
      raise Pundit::NotAuthorizedError unless policy(@item).toggle_tag?(tag)

      removed = false
      if @item.tags.exists?(tag.id)
        removed = true
        @item.tags.destroy(tag)
      else
        suppress(ActiveRecord::RecordNotUnique) do
          @item.tags << tag
        end
      end

      respond_to do |format|
        format.turbo_stream do
          render partial: (removed ? "tags/destroy" : "tags/create"), locals: { item: @item, tag: }
        end
        format.any { redirect_back fallback_location: @event }
      end
    end

    def invoice_as_personal_transaction
      authorize @item

      personal_tx = PersonalTransaction.new(ledger_item: @item, reporter: current_user)

      if personal_tx.save
        flash[:success] = "We've sent an invoice for repayment to #{personal_tx.invoice.sponsor.contact_email}."
        return redirect_to personal_tx.invoice
      end

      if (existing = @item.reload_personal_transaction)
        flash[:error] = "A repayment invoice already exists for this transaction."
        redirect_to existing.invoice
      else
        flash[:error] = personal_tx.errors.full_messages.to_sentence
        redirect_to @item.hcb_code
      end
    end

    private

    def set_item
      @item = Ledger::Item.find_by_hashid!(params[:item_id])
    end

  end

end
