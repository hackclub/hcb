# frozen_string_literal: true

# Rails' `date_select` renders three bare <select>s whose ids end in _1i, _2i
# and _3i. There is no "user_birthday" for `form.label :birthday` to point at,
# and none of the three has a name of its own.
module DateSelectHelper
  PART_NAMES = { "1i" => "Year", "2i" => "Month", "3i" => "Day" }.freeze
  private_constant :PART_NAMES

  # The visible label for `date_select_group`. Clicking it focuses the month,
  # the first select at every call site. Rails adds the form's namespace to
  # `for` itself, so that id is built without it.
  def date_select_label(form, method, text = nil, **options, &)
    form.label(method, text, id: form.field_id(method, :label), for: field_id(form.object_name, method, "2i"), **options, &)
  end

  # The selects in a group named by `date_select_label`, each with its own name.
  # The selects stay direct children of the wrapper, which `.onboarding` and
  # birthday_controller.js both rely on.
  def date_select_group(form, method, options = {}, html_options = {}, **wrapper_options)
    selects = Nokogiri::HTML5.fragment(form.date_select(method, options, html_options))
    selects.css("select").each { |select| select["aria-label"] = PART_NAMES.fetch(select["id"][/\di\z/]) }

    tag.div(selects.to_html.html_safe, role: "group", aria: { labelledby: form.field_id(method, :label) }, **wrapper_options) # rubocop:disable Rails/OutputSafety
  end
end
