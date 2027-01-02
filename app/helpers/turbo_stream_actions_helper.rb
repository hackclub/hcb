# frozen_string_literal: true

module TurboStreamActionsHelper
  def refresh_link_modals
    turbo_stream_action_tag :refresh_link_modals
  end

  # Shows or hides every button that opens the Receipt Bin's picker
  # (`data-receipt-bin-picker`), for when the bin fills up or empties.
  def toggle_receipt_bin_pickers(visible:)
    turbo_stream_action_tag :toggle_receipt_bin_pickers, visible:
  end

  def refresh_suggested_pairings
    turbo_stream_action_tag :refresh_suggested_pairings
  end

  def open_modal(target)
    turbo_stream_action_tag :open_modal, target: target
  end
end

Turbo::Streams::TagBuilder.prepend(TurboStreamActionsHelper)
