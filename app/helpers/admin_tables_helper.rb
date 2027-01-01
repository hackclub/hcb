# frozen_string_literal: true

module AdminTablesHelper
  # A table row's "View" pop icon in the admin redesign. It opens in a new tab;
  # pass popover `data` and a plain click opens the popover instead.
  def admin_view_icon(path, **options)
    pop_icon_to "external", path, "aria-label": "View", target: "_blank", **options
  end

  # A row's "View" link in the frames on a user's admin page: the pop icon with
  # the admin redesign, the plain link without it.
  def admin_view_link(path, **options)
    if Admin::SidebarLayout.enabled_for?(current_user)
      admin_view_icon(path, **options)
    else
      link_to "View", path, **options
    end
  end

  # A card grant as admin pages name it: by the address it was sent to, for
  # viewers CardGrantPolicy#view_email? lets see it.
  def admin_card_grant_name(card_grant)
    allowed_to?(:view_email?, card_grant) ? "#{card_grant.email}'s card grant" : "card grant ##{card_grant.id}"
  end

  # A ledger as admin pages name it: by whose it is rather than by its own id.
  def admin_ledger_description(ledger)
    if ledger.event
      "#{ledger.event.name} (event #{ledger.event.id})"
    elsif ledger.card_grant
      "#{admin_card_grant_name(ledger.card_grant)} (#{ledger.card_grant.id})"
    else
      "ledger ##{ledger.id}"
    end
  end

  # Words that pick a badge colour when a caller doesn't pass one, matched as
  # substrings of the snake_cased state. Groups are tried top to bottom and the
  # first group with any match wins, so error words beat pending words:
  # "pending_void" is an error. Prefer passing the model's own colour.
  ADMIN_STATUS_COLORS = {
    "error"   => %w[reject fail declin cancel void deactivat revok return error denied frozen overdue past_due unpaid],
    "pending" => %w[pending review waiting processing in_transit unverified draft submitted queued incomplete],
    "muted"   => %w[archiv inactive expired closed deleted none unset],
    "success" => %w[deposit approv complet paid sent settled active verified signed clear success issued accepted],
  }.freeze

  # A status pill for an admin table cell. Pass the raw state (a string or
  # symbol, e.g. `ach.aasm_state`) and an optional colour (`success`,
  # `pending`, `error`, `warning`, `info`, `muted`…); without one the colour is
  # guessed from the state's wording.
  def admin_status_badge(state, color = nil, **options)
    return content_tag(:span, "—", class: "muted") if state.blank?

    key = state.to_s.underscore.tr(" ", "_")
    color ||= ADMIN_STATUS_COLORS.find { |_, words| words.any? { |word| key.include?(word) } }&.first || "muted"
    text = state.is_a?(Symbol) || state.to_s.match?(/\A[a-z0-9_]+\z/) ? key.humanize : state.to_s

    content_tag :span, text, **options, class: ["badge admin-status ml-0 bg-#{color}", options[:class]].compact.join(" ")
  end

  # A Yes/No pill for a boolean column.
  def admin_boolean_badge(value)
    value ? admin_status_badge("Yes", "success") : admin_status_badge("No", "muted")
  end

  # The red "Overdue" pill shown next to a stuck record's status.
  def admin_overdue_badge
    admin_status_badge("Overdue", "error")
  end
end
