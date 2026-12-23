# frozen_string_literal: true

module PopoverHelper
  # Builds the data attributes hash for triggering the shared popover modal.
  #
  # Usage in views:
  #   link_to "Label", href, data: popover_data(title: "...", src: "/path", ...)
  def popover_data(title:, src:, frame_id:, state_url:, external_link: nil, state_title: nil, size: nil, subtitle: nil, subtitle_url: nil)
    {
      turbo_frame: "_top",
      modal: "shared_popover",
      popover_title: title,
      popover_subtitle: subtitle,
      popover_subtitle_url: subtitle_url,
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
      external_link: url_for(hcb_code)
    )
  end

  def ledger_item_popover_data(item, title: nil, state_title: nil)
    # Serve the ledger item popover to anyone the ledger item show page itself
    # is served to, so a row's popover and its link open the same rendering.
    # Everyone else gets the HCB code popover instead — otherwise the injected
    # frame id (lit_…) wouldn't match the HCB page's frame (txn_…) and the
    # popover would render empty.
    if allowed_to?(:show?, item)
      popover_data(
        title: title || item.pretty_title,
        src: item.popover_path,
        frame_id: item.public_id,
        state_url: ledger_item_path(item),
        external_link: ledger_item_path(item),
        state_title:
      )
    else
      hcb_code = item.hcb_code

      # fall back to links for items that don't have an HCB code
      return { turbo: false } unless hcb_code

      hcb_code_popover_data(hcb_code).merge({ popover_title: title, popover_state_title: state_title }.compact)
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
    return { turbo_frame: "_top" } if stripe_card.card_grant.present? && !allowed_to?(:open_grant_card_page?, stripe_card)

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

  # Each record type an admin can review in a popover (transfers, transactions,
  # Google Workspaces): what to call it, and the route helper for its "Process"
  # screen. Add a type here to give its table rows a Process popover. Each
  # screen renders itself as a bare turbo frame inside the popover (see
  # `Admin::ReviewRedirect#render_process_screen`) and still works as a full
  # page, which is what the pop-out link goes to.
  ADMIN_PROCESS_SCREENS = {
    "AchTransfer"          => { label: "ACH transfer", path: :ach_start_approval_admin_path },
    "Wire"                 => { label: "Wire", path: :wire_process_admin_path },
    "WiseTransfer"         => { label: "Wise transfer", path: :wise_transfer_process_admin_path },
    "PaypalTransfer"       => { label: "PayPal transfer", path: :paypal_transfer_process_admin_path },
    "IncreaseCheck"        => { label: "Check", path: :increase_check_process_admin_path },
    "Disbursement"         => { label: "Disbursement", path: :disbursement_process_admin_path },
    "Invoice"              => { label: "Invoice", path: :invoice_process_admin_path },
    "CanonicalTransaction" => { label: "Transaction", path: :transaction_admin_path },
    "GSuite"               => { label: "Google Workspace", path: :google_workspace_process_admin_path },
  }.freeze
  private_constant :ADMIN_PROCESS_SCREENS

  def admin_process_popover_data(record)
    return {} unless admin_popovers_enabled?

    screen = ADMIN_PROCESS_SCREENS[record.class.name]
    return {} if screen.nil?

    path = admin_process_path(record)

    popover_data(
      title: "#{screen[:label]} ##{record.id} · #{admin_process_title_detail(record)}",
      subtitle: admin_popover_subtitle(record),
      subtitle_url: admin_popover_subtitle_url(record),
      src: path,
      frame_id: admin_process_frame_id(record),
      state_url: path,
      external_link: path,
      size: "lg"
    )
  end

  # What follows the label in the popover's title: the amount, or the domain for
  # a Google Workspace, which has none. Wires and Wise transfers carry their own
  # currency; everything else is USD. Mirrors how the index tables format these.
  def admin_process_title_detail(record)
    case record
    when ::GSuite
      record.domain
    when ::Wire, ::WiseTransfer
      Money.from_cents(record.amount_cents, record.currency).format
    when ::Invoice
      render_money(record.item_amount)
    else
      render_money(record.amount)
    end
  end

  # Also used by the process views themselves, so the frame they render always
  # matches the one the popover creates for it.
  def admin_process_frame_id(record)
    "#{record.class.name.underscore}_process_#{record.id}"
  end

  def admin_process_path(record)
    screen = ADMIN_PROCESS_SCREENS[record.class.name]
    return unless screen

    # Invoices param to their friendly_id slug, but invoice_process looks them
    # up with a plain find, so it needs the numeric id.
    public_send(screen[:path], record.is_a?(::Invoice) ? record.id : record)
  end

  # A user's admin settings, from admin tables. Its two columns get the wide
  # popover. Only the redesign's `+sidebar` settings page renders the frame.
  def user_admin_popover_data(user)
    return {} unless user && admin_popovers_enabled? && Admin::SidebarLayout.enabled_for?(current_user)

    path = admin_user_path(user)
    popover_data(
      title: user.name,
      subtitle: user.email,
      src: path,
      frame_id: user_admin_frame_id(user),
      state_url: path,
      external_link: path,
      size: "lg"
    )
  end

  def user_admin_frame_id(user)
    "user_admin_#{user.id}"
  end

  def recurring_donation_popover_data(recurring_donation)
    path = recurring_donation_path(recurring_donation.url_hash)
    popover_data(
      title: "#{recurring_donation.name(show_anonymous: true)} · #{render_money(recurring_donation.amount)}/month",
      src: recurring_donation_path(recurring_donation.url_hash, frame: true),
      frame_id: dom_id(recurring_donation),
      state_url: path,
      external_link: path
    )
  end

  # A week's ledger audit, from the audits table. Its frame walks through the
  # audit's pending tasks, one after another, without leaving the popover.
  def ledger_audit_popover_data(ledger_audit)
    path = admin_ledger_audit_path(ledger_audit)
    popover_data(
      title: "Ledger audit · #{ledger_audit.week_label}",
      src: path,
      frame_id: dom_id(ledger_audit),
      state_url: path,
      external_link: path,
      size: "lg"
    )
  end

  def organizer_position_deletion_request_popover_data(opdr)
    path = organizer_position_deletion_request_path(opdr)
    popover_data(
      title: "Deletion request ##{opdr.id}",
      subtitle: opdr.event.name,
      subtitle_url: event_path(opdr.event),
      src: path,
      frame_id: dom_id(opdr),
      state_url: path,
      external_link: path
    )
  end

  # A shared document, from the common documents grid.
  def common_document_popover_data(document)
    popover_data(
      title: document.name,
      src: document_path(document, frame: true),
      frame_id: dom_id(document),
      state_url: document_path(document),
      external_link: document_path(document)
    )
  end

  # An invoice contact, from an event's contacts page. `edit: true` opens it
  # straight to its form. The URL stays on the contact either way: saving or
  # cancelling returns to its details within the frame, which the popover's
  # URL and title don't follow.
  def sponsor_popover_data(sponsor, edit: false)
    popover_data(
      title: sponsor.name,
      src: edit ? edit_sponsor_path(sponsor, frame: true) : sponsor_path(sponsor, frame: true),
      frame_id: dom_id(sponsor),
      state_url: sponsor_path(sponsor),
      external_link: sponsor_path(sponsor)
    )
  end

  def legal_entity_popover_data(legal_entity)
    popover_data(
      title: "Payment information for #{legal_entity.name.presence || legal_entity.display_name}",
      src: legal_entity_path(legal_entity, frame: true),
      frame_id: "legal_entity_#{legal_entity.hashid}",
      state_url: legal_entity_path(legal_entity),
      external_link: legal_entity_path(legal_entity)
    )
  end

  # Admin pages are only reachable by admins, so popovers are always available
  # there — no feature flag needed.
  def admin_popovers_enabled?
    allowed_to?(:open_admin_popovers?, :staff)
  end

  # Returns the popover data attributes for a record, or an empty hash when the
  # record can't be shown in a popover. Designed to be spread into `link_to` /
  # `pop_icon_to` calls in admin views:
  #
  #   link_to ct.memo, transaction_path(ct), data: admin_popover_data_for(ct)
  #
  # Pass `title:` for an HcbCode whose transactions aren't preloaded, to skip
  # HcbCode#pretty_title's queries.
  # `ledger_item: true` opens the record's ledger item rather than its HCB code,
  # for rows whose link goes to the ledger item. `external_link:` points the
  # popover's full-page link somewhere other than the HCB code, for rows whose
  # link goes to a page of their own. `hcb_codes:` is the page's HcbCodes
  # indexed by code (see AdminController#admin_popover_hcb_codes), so a table
  # doesn't look one up per row.
  def admin_popover_data_for(record, title: nil, ledger_item: false, external_link: nil, hcb_codes: nil)
    return {} unless admin_popovers_enabled? && record

    item = record.try(:ledger_item) if ledger_item
    data =
      if item.is_a?(::Ledger::Item) && item.hcb_code.present?
        ledger_item_popover_data(item, title: title || admin_popover_title(record))
      else
        case record
        when ::StripeCard then stripe_card_popover_data(record)
        when ::Employee then employee_popover_data(record)
        when ::Payment then payment_popover_data(record)
        when ::Ledger::Item then record.hcb_code.present? ? ledger_item_popover_data(record) : {}
        when ::LegalEntity then legal_entity_popover_data(record)
        when ::RecurringDonation then recurring_donation_popover_data(record)
        when ::HcbCode then hcb_code_popover_data(record, title:)
        else
          # These run once per table row, so take the title from the row's own
          # columns rather than HcbCode#pretty_title (which sums its transactions),
          # and never create a missing HcbCode on a GET.
          hcb_code = admin_popover_hcb_code(record, hcb_codes)
          hcb_code.present? ? hcb_code_popover_data(hcb_code, title: title || admin_popover_title(record)) : {}
        end
      end

    return data if data.empty?

    data = data.merge(popover_external_link: external_link) if external_link
    data.merge(
      popover_subtitle: admin_popover_subtitle(record),
      popover_subtitle_url: admin_popover_subtitle_url(record)
    ).compact
  end

  # The record's HcbCode if one exists, without `local_hcb_code`'s
  # find_or_create_by. Uses the association where the model has one, so callers
  # can preload it, or reads it from `hcb_codes` when the caller loaded them.
  def admin_popover_hcb_code(record, hcb_codes = nil)
    return record.local_hcb_code if record.class.reflect_on_association(:local_hcb_code)

    code = record.is_a?(::Disbursement) ? record.outgoing_hcb_code : record.try(:hcb_code)
    return unless code.is_a?(String)

    hcb_codes ? hcb_codes[code] : ::HcbCode.find_by(hcb_code: code)
  end

  def admin_popover_title(record)
    label = (record.memo.presence if record.has_attribute?(:memo)) || record.model_name.human
    amount_attribute = %i[amount_cents amount item_amount].find { |attribute| record.has_attribute?(attribute) }
    return label unless amount_attribute

    "#{label} · #{admin_popover_amount(record, record[amount_attribute].to_i.abs)}"
  end

  # Wires and Wise transfers store their amount in the record's own currency,
  # so only format as dollars when that's what it is.
  def admin_popover_amount(record, amount_cents)
    currency = (record.currency.presence if record.has_attribute?(:currency)) || "USD"
    return render_money(amount_cents) if currency == "USD"

    "#{Money.from_cents(amount_cents, currency).format} #{currency}"
  end

  # Admin tables span every organization, so name it above the popover's title.
  # The user-facing titles leave the org out on purpose — you already know which
  # org you're looking at — and appending it there would just wrap.
  def admin_popover_subtitle(record)
    event = admin_popover_event(record)
    return if event&.name.blank?

    event.name
  end

  # Links the subtitle to the organization, opened in a new tab so the table
  # and popover stay put.
  def admin_popover_subtitle_url(record)
    event = admin_popover_event(record)
    return if event&.name.blank?

    event_path(event)
  end

  # HcbCode#event falls back to loading the events of every transaction when
  # the code isn't mapped yet. A subtitle isn't worth that on every table row,
  # so read only the (preloadable) association.
  def admin_popover_event(record)
    return record.association(:event).reader if record.is_a?(::HcbCode)

    record.try(:event)
  end
end
