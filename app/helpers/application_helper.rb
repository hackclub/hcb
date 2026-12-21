# frozen_string_literal: true

module ApplicationHelper
  include ActionView::Helpers
  include LocalTimeHelper

  include ActivitiesHelper
  include AdminReviewHelper
  include AdminTablesHelper
  include AuditLogHelper
  include ComboboxHelper
  include CommentsHelper
  include DateFormatHelper
  include DisputesHelper
  include DonationsHelper
  include EmburseCardsHelper
  include EventsHelper
  include GSuitesHelper
  include HcbCodeHelper
  include InvoicesHelper
  include LegalEntitiesHelper
  include LoginsHelper
  include LogoHelper
  include ModalHelper
  include OrganizerPosition::Spending::AllowancesHelper
  include PayeesHelper
  include PopoverHelper
  include ReceiptsHelper
  include Reimbursement::ExpensesHelper
  include SeasonalHelper
  include SessionsHelper
  include StaticPagesHelper
  include StripeAuthorizationsHelper
  include StripeCardsHelper
  include TagsHelper
  include ToursHelper
  include TurboStreamActionsHelper
  include UsersHelper

  # Flash keys that aren't messages, and so are never rendered as one.
  def renderable_flash
    flash.to_h.except("confetti", "confetti_emojis", "popover", "success_link")
  end

  # Inline image for PDF templates; the renderer can't reach our asset host from dev.
  def pdf_asset_base64(path)
    "data:#{Marcel::MimeType.for(name: path)};base64,#{Base64.strict_encode64(Rails.root.join("app/assets/images", path).binread)}"
  end

  def upsert_query_params(**new_params)
    params = request.query_parameters || {}
    params.merge(new_params)
  end

  def sorted_relation(relation, columns, sort:, default_direction: :desc)
    default_column = columns.find { |c| c[:default] } || columns.first

    sort_key, sort_direction = allowed_to?(:sort_tables?, @event) && sort&.first ? sort : [default_column[:key], default_direction]

    sort_direction = sort_direction.to_s.in?(%w[asc desc]) ? sort_direction : default_direction.to_s
    column_def = columns.find { |c| c[:key] == sort_key.to_s } || default_column
    relation = relation.left_joins(column_def[:join]) if column_def[:join]

    if column_def[:order]
      column_def[:order].call(relation, sort_direction.to_sym)
    else
      relation.order(column_def.fetch(:column, column_def[:key]) => sort_direction)
    end
  end

  def render_money(amount, opts = {})
    amount = amount.cents if amount.is_a?(Money)

    unit = opts[:unit] || "$"
    trunc = opts[:trunc] || false

    num = BigDecimal((amount || 0).to_s) / 100
    if trunc
      if num >= 1_000_000
        "#{number_to_currency(num / 1_000_000, precision: 1, unit:)}m"
      elsif num >= 1_000
        "#{number_to_currency(num / 1_000, precision: 1, unit:)}k"
      else
        number_to_currency(num, unit:)
      end
    else
      number_to_currency(num, unit:)
    end
  end

  def render_money_short(amount, opts = {})
    render_money(amount, opts).remove(".00")
  end

  def render_money_amount(amount, opts = {})
    opts[:unit] = ""
    render_money(amount, opts)
  end

  def render_percentage(decimal, params = {})
    precision = params[:precision] || 2
    number_to_percentage(decimal * 100, precision:)
  end

  def render_address(obj)
    content = []
    content << [obj.address_line1, tag.br].join("")
    content << [obj.address_line2 + tag.br].join("") if obj.address_line2.present?
    content << [obj.address_city, obj.address_state, obj.address_postal_code].join(", ")
    content_tag(:span, sanitize(content.join))
  end

  def blankslate(text, **options)
    other_options = options.except(:class)
    content_tag(:p, text, class: "center mt0 mb0 pt4 pb4 muted font-medium h3 w-full rounded-lg border border-gray-200 dark:border-gray-700 #{options[:class]}", **other_options)
  end

  def list_badge_for(count, item, glyph, optional: false, required: false, **options)
    return nil if optional && count == 0

    icon = inline_icon(glyph, size: 20, 'aria-hidden': true)

    content_tag(:span,
                icon + count.to_s,
                'aria-label': pluralize(count, item),
                class: "list-badge tooltipped tooltipped--w #{required && count == 0 ? 'b--warning warning' : ''} #{options[:class]}")
  end

  def badge_for(value, **options)
    content_tag :span, value, class: "badge #{options[:class]} #{'bg-muted' if [0, "Pending"].include?(value)}"
  end

  def status_badge(type = :pending)
    content_tag :span, "", class: "status bg-#{type}"
  end

  def pop_icon_to(icon, url, icon_size: 28, **options)
    link_to url, options.merge(class: "pop #{options[:class] || ""}") do
      inline_icon icon, size: icon_size
    end
  end

  def no_app_shell
    @no_app_shell = true
  end

  def no_transparency_header
    @no_transparency_header = true
  end

  def form_errors(model, name = nil, prefix = "We couldn't save this")
    return if model.errors.none?

    name ||= model.class.name.underscore.humanize.downcase

    errors_list = content_tag :ul do
      model.errors.full_messages.map do |message|
        concat(content_tag(:li, message))
      end
    end

    content_tag :div, class: "error-card", data: { turbo_temporary: true } do
      content_tag(:h2, "#{prefix} #{name} because of #{pluralize(model.errors.size, 'error')}.") +
        errors_list
    end
  end

  def carousel(content, current_slide, &block)
    content_tag :div, class: "carousel", data: { "controller": "carousel", "carousel-target": "carousel", "carousel-slide-value": current_slide.to_s, "carousel-length-value": content.length.to_s } do
      (content_tag :button, class: "carousel__button carousel__button--left pop", data: { "carousel-target": "left" } do
        inline_icon "view-back", size: 40
      end) +
        (content_tag :div, class: "carousel__items" do
          content.map.with_index do |item, index|
            content_tag :div, class: "carousel__item #{index == current_slide ? 'carousel__item--active' : ''}" do
              block.call(item, index)
            end
          end.join.html_safe
        end) +
        (content_tag :button, class: "carousel__button carousel__button--right pop", data: { "carousel-target": "right" } do
          inline_icon "view-back", size: 40
        end)
    end
  end

  def relative_timestamp(time, **options)
    relative = time > 1.minute.ago ? "just now" : "#{time_ago_in_words time} ago"
    content_tag :span, "#{options[:prefix]}#{relative}#{options[:suffix]}", options.merge(title: time)
  end

  ICON_HTML_CACHE_MAX_SIZE = 2_000
  INLINE_ICON_SVG_CACHE = Concurrent::Map.new
  INLINE_ICON_HTML_CACHE = Concurrent::Map.new
  MERCHANT_ICON_SVG_CACHE = Concurrent::Map.new
  MERCHANT_ICON_HTML_CACHE = Concurrent::Map.new

  def inline_icon(filename, **options)
    name = filename.to_s
    attrs = normalize_inline_icon_options(options)

    if Rails.env.development?
      file = File.read(Rails.root.join("app", "assets", "images", "icons", "#{name}.svg"))
      return render_svg_fragment(Nokogiri::HTML::DocumentFragment.parse(file), attrs)
    end

    cache_key = [name, attrs]
    cached = INLINE_ICON_HTML_CACHE[cache_key]
    return cached if cached

    fragment = INLINE_ICON_SVG_CACHE.compute_if_absent(name) do
      file = File.read(Rails.root.join("app", "assets", "images", "icons", "#{name}.svg"))
      Nokogiri::HTML::DocumentFragment.parse(file)
    end

    rendered = render_svg_fragment(fragment, attrs)
    INLINE_ICON_HTML_CACHE[cache_key] = rendered if INLINE_ICON_HTML_CACHE.size < ICON_HTML_CACHE_MAX_SIZE
    rendered
  end

  def merchant_icon(yellow_pages_merchant, **options)
    merchant_key = yellow_pages_merchant.name
    attrs = normalize_merchant_icon_options(options)

    if !Rails.env.development? && merchant_key.present?
      cache_key = [merchant_key, attrs]
      if MERCHANT_ICON_HTML_CACHE.key?(cache_key)
        return MERCHANT_ICON_HTML_CACHE[cache_key]
      end

      fragment = MERCHANT_ICON_SVG_CACHE.compute_if_absent(merchant_key) do
        raw_icon = yellow_pages_merchant.icon
        raw_icon.present? ? Nokogiri::HTML::DocumentFragment.parse(raw_icon) : :none
      end
      return nil if fragment == :none

      rendered = render_svg_fragment(fragment, attrs)
      MERCHANT_ICON_HTML_CACHE[cache_key] = rendered if MERCHANT_ICON_HTML_CACHE.size < ICON_HTML_CACHE_MAX_SIZE
      return rendered
    end

    raw_icon = yellow_pages_merchant.icon
    return nil unless raw_icon.present?

    render_svg_fragment(Nokogiri::HTML::DocumentFragment.parse(raw_icon), attrs)
  end

  def help_message
    content_tag :span, "Contact the HCB team at #{help_email} or call #{help_phone} for urgent requests.".html_safe
  end

  def help_email
    mail_to "hcb@hackclub.com", class: "nowrap"
  end

  def help_phone
    phone_to "+18442372290", "+1 (844) 237 2290", class: "nowrap"
  end

  def home_action_size
    @home_size.to_i > 48 ? 36 : 28
  end

  def parent_layout(name)
    @view_flow.set(:layout, output_buffer)
    output = render(template: "layouts/#{name}")
    self.output_buffer = ActionView::OutputBuffer.new(output)
  end

  def page_xl
    content_for(:container_class) { "container--xl" }
  end

  def page_full
    content_for(:container_class) { "container--full" }
  end

  def page_md
    content_for(:container_class) { "container--md" }
  end

  def page_sm
    content_for(:container_class) { "container--sm" }
  end

  def page_xs
    content_for(:container_class) { "container--xs" }
  end

  def title(text)
    content_for :title, text
  end

  # Used for transfer layout, which has a subtitle in the navbar
  def subtitle(text)
    content_for :subtitle, text
  end

  def admin_inspectable_attributes(record)
    stripe_obj = begin
      record.stripe_obj
    rescue Stripe::InvalidRequestError
      Rails.logger.warn "Can't access stripe object, skipping"
      nil
    rescue NoMethodError
      Rails.logger.warn "Not a stripe object, skipping"
      nil
    end

    if stripe_obj.nil?
      admin_inspectable_fields(record)
    else
      result = {}
      result[record.class] = admin_inspectable_fields(record)
      result["stripe_obj"] = stripe_obj

      result
    end
  end

  # A record's fields for the staff inspector, without the ones Lockbox
  # decrypts (its JSON already left them out). The pages made for those
  # fields check who may see them.
  def admin_inspectable_fields(record)
    encrypted = record.class.try(:lockbox_attributes)&.keys&.map(&:to_s) || []
    (record.attribute_names - encrypted).index_with { |name| record.read_attribute(name) }
  end

  def development_mode_flavor
    [
      "Drop the tables for all I care.",
      "More, tonight at 9.",
      "Go wild.",
      "But, the night is still young.",
      "You coward.",
      "Now go write some code?",
      "AKA a world of pure imagination"
    ].sample
  end

  def tooltipped_logo?
    !Rails.env.production? || user_birthday?
  end

  require "json"

  def json(obj)
    JSON.pretty_generate(obj.as_json)
  end

  def fillout_form(id, params = {}, prefix: "")
    query = params.transform_keys { |k| prefix + k }
    "https://forms.hackclub.com/t/#{id}?#{URI.encode_www_form(query)}"
  end

  def redacted_amount
    tag.span class: "tooltipped tooltipped--w", style: "cursor: default", "aria-label": "Hidden for security" do
      tag.span(style: "filter: blur(5px)") { "$0.00" }
    end
  end

  def copy_to_clipboard(clipboard_value, tooltip_direction: "n", **options, &block)
    # If block is not given, use clipboard_value as the rendered content
    block ||= ->(_) { clipboard_value }
    return yield if options.delete(:if) == false

    css_classes = "pointer tooltipped tooltipped--#{tooltip_direction} #{options.delete(:class)}"
    tag.span "data-controller": "clipboard", "data-clipboard-text-value": clipboard_value, class: css_classes, "aria-label": "Click to copy", "data-action": "click->clipboard#copy", **options, &block
  end

  def settings_tab(active: false, &block)
    if active
      tag.li(class: "active", data: { controller: "scroll-into-view" }, &block)
    else
      tag.li(&block)
    end
  end

  def possessive(name)
    name + (name.ends_with?("s") ? "'" : "'s")
  end

  def error_boundary(fallback: nil, fallback_text: nil, ignored_errors: [], &block)
    capture(&block)
  rescue => e
    Rails.error.report(e) unless e.in?(ignored_errors)

    return content_tag(:p, fallback_text || "That didn't work, sorry.") unless fallback

    fallback
  end

  # Link to a User-generated content that we can't trust. User-provided URIs may
  # contain XSS (https://brakemanscanner.org/docs/warning_types/link_to_href/).
  #
  # This method is almost compatible with `link_to`, except that the second
  # positional argument must be a string, and it doesn't support the block form.
  def ugc_link_to(name, string, *options)
    begin
      uri = URI.parse(string)
    rescue URI::InvalidURIError
      # no op
    end
    parse_failure = uri.nil?
    safe = uri&.scheme.nil? || uri&.scheme&.in?(%w[http https])

    if parse_failure || !safe
      # Could be either an invalid URI, or a non http/https link (such as
      # javascript XSS attack). Either way, we don't want to link to it.
      return capture { content_tag(:a, name, *options) } # empty href
    end

    # The link is safe, render it like normal
    capture { link_to(name, uri.to_s, *options) }
  end

  # Sanitizes a URL that we've stored (or that a third party handed us) before
  # it's used as an `href`. Returns nil for anything that isn't a plain http(s)
  # URL, so a stored `javascript:` link can never make it into the page.
  #
  # Prefer `ugc_link_to` when you're linking user-generated content; this is for
  # the block form of `link_to`, which `ugc_link_to` doesn't support.
  def external_url(url)
    uri = begin
      URI.parse(url.to_s)
    rescue URI::InvalidURIError
      nil
    end

    return nil unless uri&.scheme&.downcase&.in?(%w[http https]) && uri.host.present?

    ERB::Util.html_escape(uri.to_s)
  end

  def dropdown_button(button_class: "bg-success", template: ->(value) { value }, **options)
    return content_tag :div, class: "relative w-fit #{options[:class]}", data: { controller: "dropdown-button", "dropdown-button-target": "container" } do
      (content_tag :div, class: "dropdown-button__container", **options[:button_container_options] do
        (content_tag :button, class: "btn !transform-none rounded-l-xl rounded-r-none #{button_class}", **options[:button_options] do
          (inline_icon options[:button_icon]) +
          (content_tag :span, template.call(options[:options][0][1]), class: "truncate", data: { "dropdown-button-target": "text", "template": template })
        end) +
        (content_tag :button, type: "button", class: "btn !transform-none rounded-r-xl rounded-l-none !w-12 ml-[2px] #{button_class}", data: { action: "click->dropdown-button#toggle" } do
          inline_icon "down-caret", class: "!mr-0"
        end)
      end) +
      (content_tag :div, class: "dropdown-button__menu fade-card-hide #{options[:menu_class]}", data: { "dropdown-button-target": "menu" } do
        content_tag :div do
          options[:options].map.with_index do |option, index|
            (options[:form].radio_button sanitize(options[:name]), option[1], { checked: index == 0, data: { action: "change->dropdown-button#change", "dropdown-button-target": "select", "label": sanitize(template.call(option[1])) } }) +
            (options[:form].label sanitize(options[:name]), value: option[1] do
              (tag.strong sanitize(option[0])) + (tag.p sanitize(option[2]))
            end)
          end.join.html_safe
        end
      end)
    end
  end

  # Functions as a link_to that shows text on larger screens and just the icon on smaller screens
  def responsive_link_to(href, text:, icon:, **options)
    text_class = "#{options[:class]} hidden md:flex"
    icon_class = "#{options[:class]} flex md:hidden"
    safe_join([
                link_to(text, href, options.merge(class: text_class)),
                link_to(href, options.merge(class: icon_class)) do
                  inline_icon icon, class: "!m-0"
                end
              ])
  end

  def mobile_button_to(href, text:, icon:, **options)
    text_form_class = "#{options[:form_class]} hidden md:flex"
    icon_form_class = "#{options[:form_class]} flex md:hidden"
    safe_join([
                button_to(text, href, options.merge(form_class: text_form_class)),
                button_to(href, options.merge(form_class: icon_form_class)) do
                  inline_icon icon, class: "!m-0"
                end
              ])
  end

  private

  def normalize_inline_icon_options(options)
    attrs = {}
    options.each { |key, value| attrs[key.to_s] = value }
    attrs["style"] ||= ""
    if (size = attrs.delete("size"))
      attrs["width"] ||= size
      attrs["height"] ||= size
    end
    attrs["aria-hidden"] = true unless attrs["aria-label"]
    attrs
  end

  def normalize_merchant_icon_options(options)
    attrs = {}
    options.each { |key, value| attrs[key.to_s] = value }
    attrs["style"] ||= ""
    if (size = attrs.delete("size"))
      attrs["width"] ||= size
      attrs["height"] ||= size
    end
    attrs
  end

  def render_svg_fragment(fragment, attrs)
    doc = fragment.dup
    svg = doc.at_css("svg")
    attrs.each { |key, value| svg[key] = value }
    doc.to_html.html_safe.freeze
  end

end
