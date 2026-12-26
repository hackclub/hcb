# frozen_string_literal: true

class TagsController < ApplicationController
  include SetEvent

  before_action :set_event

  def create
    authorize! @event, with: TagPolicy

    label = params[:label].strip
    tag = Tag.where(label: label, event: @event).first_or_initialize(color: params[:color], emoji: params[:emoji])
    tag.save unless tag.persisted?

    if !tag.persisted? && tag.errors.of_kind?(:label, :taken)
      # Another request created this same tag concurrently (e.g. a double
      # submit) between our lookup above and our attempted create. Use the
      # tag it created instead of carrying forward an invalid record.
      tag = Tag.find_by(label: label, event: @event) || tag
    end

    if params[:ledger_item_id].present?
      ledger_item = Ledger::Item.find_by_hashid!(params[:ledger_item_id])
      raise Authz::Forbidden unless policy_for(record: ledger_item).toggle_tag?(tag)

      suppress(ActiveRecord::RecordNotUnique) do
        ledger_item.tags << tag
      end
    end

    redirect_back fallback_location: @event
  end

  def update
    tag = @event.tags.find_by_hashid!(params[:id])

    authorize! tag

    tag.update(label: params[:label].strip, color: params[:color], emoji: params[:emoji])

    redirect_back fallback_location: @event
  end

  # Drag-and-drop on the tags settings page: move one tag to `index` and
  # renumber the event's tags around it (see tag_sort_controller.js).
  def set_index
    tag = @event.tags.find_by_hashid!(params[:id])

    authorize! tag, to: :update?

    index = Integer(params.require(:index), exception: false)
    tags = @event.tags.to_a
    return head :bad_request if index.nil? || !index.between?(0, tags.size - 1)

    tags.delete(tag)
    tags.insert(index, tag)

    Tag.transaction do
      tags.each_with_index { |t, i| t.update!(sort_index: i) }
    end

    head :no_content
  end

  def destroy
    tag = @event.tags.find_by_hashid!(params[:id])

    authorize! tag

    tag.destroy!

    respond_to do |format|
      format.turbo_stream do
        streams = [turbo_stream.remove_all("[data-tag='#{tag.hashid}']")]
        streams << turbo_stream.remove_all(".tags__divider") if @event.tags.none?
        # The tags settings page also has a heading and a drag-to-reorder hint
        # that depend on how many tags are left, so re-render that whole
        # section. Pages without the frame (the ledger's tag menus) ignore it.
        streams << turbo_stream.replace(:tags_settings, partial: "events/settings/tags", locals: { event: @event })
        render turbo_stream: streams
      end
      format.any { redirect_back fallback_location: @event }
    end
  end

end
