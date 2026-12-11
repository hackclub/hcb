# frozen_string_literal: true

module PopoverHelper
  # Builds the data attributes hash for triggering the shared popover modal.
  #
  # Usage in views:
  #   link_to "Label", href, data: popover_data(title: "...", src: "/path", ...)
  def popover_data(title:, src:, frame_id:, state_url:, external_link: nil, state_title: nil, size: nil, subtitle: nil)
    {
      turbo_frame: "_top",
      modal: "shared_popover",
      popover_title: title,
      popover_subtitle: subtitle,
      popover_src: src,
      popover_frame_id: frame_id,
      popover_state_url: state_url,
      popover_external_link: external_link,
      popover_state_title: state_title,
      popover_size: size
    }.compact
  end

  private :popover_data

  def hcb_code_popover_data(hcb_code, event: nil, title: nil, **popover_path_params)
    popover_data(
      title: title || hcb_code.pretty_title(show_event_name: false, show_amount: true, event: event),
      src: hcb_code.popover_path(**popover_path_params),
      frame_id: hcb_code.public_id,
      state_url: hcb_code_path(hcb_code),
      external_link: hcb_code_path(hcb_code)
    )
  end

  def ledger_item_popover_data(item, title: nil, state_title: nil)
    # Serve the ledger item popover to anyone the ledger item show page itself
    # is served to, so a row's popover and its link open the same rendering.
    # Everyone else gets the HCB code popover instead — otherwise the injected
    # frame id (lit_…) wouldn't match the HCB page's frame (txn_…) and the
    # popover would render empty.
    resolved_title = title || item.pretty_title

    if policy(item).show?
      path = ledger_item_path(item)
      popover_data(
        title: resolved_title,
        src: item.popover_path,
        frame_id: item.public_id,
        state_url: path,
        external_link: path,
        state_title:
      )
    else
      hcb_code = item.hcb_code

      # fall back to links for items that don't have an HCB code
      return { turbo: false } unless hcb_code

      path = hcb_code_path(hcb_code)
      popover_data(
        title: resolved_title,
        src: hcb_code.popover_path,
        frame_id: hcb_code.public_id,
        state_url: path,
        external_link: path,
        state_title:
      )
    end
  end

  def card_grant_popover_data(card_grant, hcb_code:, event: nil, state_title: nil)
    popover_data(
      title: hcb_code.pretty_title(show_event_name: false, show_amount: true, event: event),
      src: spending_card_grant_path(card_grant, params: { frame: true }),
      frame_id: "spending_#{card_grant.public_id}",
      state_url: spending_card_grant_path(card_grant),
      external_link: spending_card_grant_path(card_grant),
      state_title: state_title
    )
  end

  def stripe_card_popover_data(stripe_card)
    # StripeCardsController#show sends everyone but auditors to the card grant
    # page for a grant card, and that page has no turbo frame to fill the
    # popover with (Turbo shows "Content missing"), so those links open the
    # grant as a full page instead.
    return { turbo_frame: "_top" } if stripe_card.card_grant.present? && !auditor_signed_in?

    popover_data(
      title: stripe_card.initially_activated ? "Card #{stripe_card.last_four}" : "Inactive card",
      src: stripe_card.popover_path,
      frame_id: "stripe_card_#{stripe_card.public_id}",
      state_url: url_for(stripe_card),
      external_link: url_for(stripe_card),
      size: "sm"
    )
  end

  def contractor_popover_data(contractor)
    path = payroll_position_path(contractor)
    popover_data(
      title: "#{contractor.payee.display_name}'s contract",
      src: payroll_position_path(contractor, frame: true),
      frame_id: "contractor_#{contractor.id}",
      state_url: path,
      external_link: path
    )
  end

  def employee_popover_data(employee)
    popover_data(
      title: "#{employee.user.name}'s payroll",
      src: employee.popover_path,
      frame_id: "employee_#{employee.hashid}",
      state_url: employee_path(employee),
      external_link: employee_path(employee)
    )
  end

  def payment_popover_data(payment)
    popover_data(
      title: "Payment to #{payment.payee.display_name}",
      src: payment.popover_path,
      frame_id: "payment_#{payment.id}",
      state_url: payment_path(payment),
      external_link: payment_path(payment)
    )
  end
end
