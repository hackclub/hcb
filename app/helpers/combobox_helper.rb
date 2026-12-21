# frozen_string_literal: true

module ComboboxHelper
  INPUT_ACTIONS = "input->combobox#onInput focus->combobox#onFocus click->combobox#onClick " \
                  "keydown->combobox#onKeydown blur->combobox#onBlur"
  private_constant :INPUT_ACTIONS

  # What people type that isn't the start of the name.
  COUNTRY_NICKNAMES = { "GB" => %w[UK Britain England Scotland Wales], "US" => %w[US America], "AE" => %w[UAE] }.freeze
  private_constant :COUNTRY_NICKNAMES

  # Pass `src`, a search endpoint, for lists that grow (organizations, users),
  # or `choices:`, `[{ value:, label:, sublabel:, keywords: }]` filtered in the browser,
  # for fixed ones (countries). With `choices:`, `selected:` can be just the
  # value. `hidden_data:` goes on the hidden field that's submitted, which
  # fires `change` when the value does.
  def combobox_tag(name, src = nil, choices: nil, selected: nil, data: {}, hidden_data: {}, **input_options)
    raise ArgumentError, "pass either a search URL or choices:, not both" if src.nil? == choices.nil?

    wrapper_class = input_options.delete(:class)
    input_id = input_options.delete(:id) || name.to_s.gsub(/\W+/, "_").delete_suffix("_")

    listbox_id = "#{input_id}_listbox"
    value, label, badge = combobox_selection(selected, choices)

    input = tag.input(
      type: "text", id: input_id, role: "combobox", class: "combobox__input",
      placeholder: "Select one…", autocomplete: "off",
      aria: { autocomplete: "both", expanded: false, controls: listbox_id },
      data: { combobox_target: "input", action: INPUT_ACTIONS },
      **input_options
    )

    wrapper_data = {
      controller: token_list("combobox", data[:controller]),
      combobox_url_value: src,
      combobox_choices_value: choices&.to_json,
      combobox_selected_value: value,
      combobox_label_value: label,
      combobox_badge_value: badge,
      **data.except(:controller)
    }

    field_data = { action: "mousedown->combobox#onFieldMousedown" }
    listbox_data = { combobox_target: "listbox", action: "scroll->combobox#onScroll mousedown->combobox#onListboxMousedown" }

    tag.div class: token_list("combobox", wrapper_class), data: wrapper_data do
      safe_join [
        tag.div(input + tag.code(class: "combobox__badge", data: { combobox_target: "badge" }) +
                tag.div(class: "combobox__handle"), class: "combobox__field", data: field_data),
        hidden_field_tag(name, value, id: nil, data: { combobox_target: "hidden", **hidden_data }),
        tag.ul(nil, role: "listbox", id: listbox_id, class: "combobox__listbox",
                    aria: { label: "Suggestions" }, hidden: true, data: listbox_data),
        tag.div(nil, class: "combobox__announcer", role: "status",
                     aria: { live: "polite" }, data: { combobox_target: "status" })
      ]
    end
  end

  # `choices:` for a country picker, also matched by three-letter ISO code
  # ("usa", "aus") and nickname ("uk"). Not by two-letter code, so typing "ch"
  # lists Chad, Chile and China rather than leading with Switzerland. Takes
  # `[alpha2, name]` pairs in the order to list them.
  def country_combobox_choices(countries = Event.countries_for_select)
    countries.map do |alpha2, name|
      keywords = [ISO3166::Country[alpha2]&.alpha3, *COUNTRY_NICKNAMES[alpha2]].compact
      { value: alpha2, label: name, keywords: }
    end
  end

  # `choices:` for picking among the handful of organizations someone is on.
  # Values are ids, which is what the forms that submit them look up.
  def event_combobox_choices(events)
    events.map { |event| { value: event.id.to_s, label: combobox_display(event) } }
  end

  def combobox_display(record)
    record.to_combobox_display
  end

  def combobox_badge(record)
    "ID: #{record.id}" if allowed_to?(:view_record_ids?, :staff)
  end

  private

  def combobox_selection(selected, choices)
    case selected
    when nil, "" then []
    when String, Symbol, Integer
      choice = choices&.find { |c| c[:value].to_s == selected.to_s }
      choice ? [choice[:value], choice[:label]] : []
    when Hash then selected.symbolize_keys.values_at(:value, :label, :badge)
    else [selected.id, combobox_display(selected), combobox_badge(selected)]
    end
  end
end
