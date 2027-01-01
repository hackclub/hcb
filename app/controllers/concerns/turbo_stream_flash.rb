# frozen_string_literal: true

module TurboStreamFlash
  private

  # Shows the updated `flash` by rendering a turbo stream which replaces the DOM
  # element which contains flash messages.
  #
  # ⚠️ Because this method renders immediately you should set your message with
  # `flash.now` before calling it.
  #
  # This can be particularly handy if you want to handle simple user
  # interactions that can occur on multiple pages with a single controller
  # action (e.g. `CanonicalTransactionsController#set_category`).
  def update_flash_via_turbo_stream(use_admin_layout: false)
    return render(turbo_stream: helpers.flash_turbo_streams) unless use_admin_layout

    render(turbo_stream: turbo_stream.replace("flash-container", partial: "admin/flash"))
  end
end
