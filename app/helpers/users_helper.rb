# frozen_string_literal: true

module UsersHelper
  # Whether to point the user at HCB Wrapped (the nav banner, or any other nudge).
  # `bank_wrapped` alone grants access to /wrapped; nudges also need
  # `bank_wrapped_discoverability`, so Wrapped can be live before it's advertised.
  def show_wrapped_nudge?(user = current_user)
    return false unless user
    return false unless Flipper.enabled?(:bank_wrapped, user) && Flipper.enabled?(:bank_wrapped_discoverability, user)

    # Contractors may not belong to any organization, so being paid through
    # HCB Payments counts too, matching what the Payday slide shows.
    user.events.not_demo_mode.funded.exists? || user.card_grants.any? || user.reimbursement_reports.any? || user.payments_received.paid_in_year(Metric.year).exists?
  end

  def users_nav(selected: nil)
    has_events = current_user&.events&.exists?

    new_homepage = current_user&.new_homepage?

    items = [
      {
        name: "Home",
        path: root_path,
        icon: "home",
        tooltip: has_events && !new_homepage ? "See all your organizations" : "See your dashboard",
        selected: selected == :home
      }
    ]

    # The new homepage only lists a few organizations and grants; these pages list them all.
    if new_homepage && has_events
      items << {
        name: "Organizations",
        path: my_organizations_path,
        icon: "bank-account",
        tooltip: "See all your organizations",
        selected: selected == :organizations
      }
    end

    if new_homepage && current_user.card_grants.exists?
      items << {
        name: "Grants",
        path: my_grants_path,
        icon: "bag",
        tooltip: "See all your grants",
        selected: selected == :grants
      }
    end

    if current_user(allow_unverified: true)&.show_first_dashboard? && !current_user(allow_unverified: true)&.redirect_to_first_dashboard?
      items << {
        name: "FIRST",
        path: first_index_path,
        tooltip: "Explore HCB for FIRST teams",
        icon: "resources",
        selected: selected == :first
      }
    end

    if current_user&.followed_events&.any?
      items << {
        name: "Feed",
        path: my_feed_path,
        tooltip: "See announcements for organizations you're following",
        icon: "announcement",
        selected: selected == :feed
      }
    end

    items << {
      name: "Cards",
      path: my_cards_path,
      icon: "card",
      tooltip: "See all your cards",
      selected: selected == :cards,
    }


    if has_events || current_user&.stripe_cards&.any? || current_user&.reimbursement_reports&.any?
      items << {
        name: "Receipts",
        path: my_inbox_path,
        icon: "receipt",
        tooltip: "See transactions awaiting receipts",
        selected: selected == :receipts,
        async_badge: my_missing_receipts_icon_path,
      }
    end

    items << {
      name: "Reimbursements",
      path: my_reimbursements_path,
      icon: "reimbursement",
      tooltip: "See expense reimbursements",
      async_badge: (my_reimbursements_icon_path if signed_in?),
      selected: selected == :reimbursements
    }

    if current_user&.payments_received&.any? || current_user&.payroll_positions&.any?
      items << {
        name: "Pay",
        path: my_pay_path,
        icon: "payment",
        tooltip: "See payments made to you",
        selected: selected == :pay
      }
    end

    if current_user&.jobs&.any? # Deprecated
      items << {
        name: "Pay",
        path: my_payroll_path,
        icon: "person-badge",
        tooltip: "Submit invoices & get paid",
        selected: selected == :payroll
      }
    end

    unless signed_in?
      items << {
        name: "Verify your email",
        path: verify_email_first_index_path,
        icon: "email-exclamation",
        tooltip: "Verify your email address",
        selected: false,
        method: :post
      }
    end

    items.compact
  end

  def gravatar_url(email, name, id, size)
    email ||= "bank@hackclub.com"

    name ||= begin
      temp = email.split("@").first.split(/[^a-z\d]/i).compact_blank
      temp.length == 1 ? temp.first.first(2) : temp.first(2).map(&:first).join
    end
    hex = Digest::SHA256.hexdigest(email.downcase.strip)
    "https://gravatar.com/avatar/#{hex}?s=#{size}&d=https%3A%2F%2Fui-avatars.com%2Fapi%2F/#{CGI.escape(name)}/#{size}/#{get_user_color(id)}/fff"
  end

  def profile_picture_for(user, size = 24, default_image: nil)
    default_image ||= "https://cdn.hackclub.com/019c256a-a9f8-7cfe-8def-b35f44a55f15/image.png"

    # profile_picture_for works with OpenStructs (used on the front end when a user isn't registered),
    # so this method shows Gravatars/initials for non-registered and allows showing of uploaded profile pictures for registered users.
    if user.nil?
      default_image
    elsif Rails.env.production? && user.is_a?(User) && user.profile_picture&.persisted?
      Rails.application.routes.url_helpers.url_for(
        user.profile_picture.variant(
          thumbnail: "#{size * 2}x#{size * 2}^",
          gravity: "center",
          extent: "#{size * 2}x#{size * 2}"
        )
      )
    else
      gravatar_url(user.email, user.initials, user.id, size * 2)
    end
  end

  def current_user_flavor_text
    [
      "You!",
      "Yourself!",
      "It's you!",
      "Someone you used to know!",
      "You probably know them!",
      "You’re currently looking in a mirror",
      "it u!",
      "Long time no see!",
      "You look great!",
      "Your best friend",
      "Hey there, big spender!",
      "Yes, you!",
      "Who do you think you are?!",
      "Who? You!",
      "You who!",
      "Yahoo!",
      "dats me!",
      "dats u!",
      "byte me!",
      "despite everything, it's still you!",
      "the person reading this :-)",
      "our favorite user currently reading this text!"
    ]
  end

  def avatar_for(user, size: 24, click_to_mention: false, default_image: nil, **options)
    src = profile_picture_for(user, size, default_image:)
    current_user = defined?(current_user) ? current_user : nil

    klasses = ["rounded-full", "shrink-none"]
    klasses << "avatar--current-user" if user && user == current_user
    klasses << options[:class] if options[:class]
    klass = klasses.join(" ")

    alt = options[:alt]
    alt ||= current_user_flavor_text.sample if user == current_user
    alt ||= user&.initials
    alt ||= ""

    options[:data] = (options[:data] || {}).merge(behavior: "mention", mention_value: "@#{user.email}") if click_to_mention && user

    image_tag(src, options.merge(loading: "lazy", alt:, width: size, height: size, class: klass))
  end

  def avatar_for_email(email, **options)
    user = User.find_by(email:)
    if user
      avatar_for(user, **options)
    else
      size = options[:size] || 24
      src = gravatar_url(email, nil, nil, size * 2)
      image_tag(src, options.merge(loading: "lazy", alt: "", class: ["rounded-full", "shrink-none", options[:class]].compact.join(" ")))
    end
  end

  def user_mention(user, default_name: "No user", click_to_mention: false, comment_mention: false, default_image: nil, **options)
    name = content_tag :span, (user&.initial_name || default_name), class: "mention__name ph-mask"
    viewer = defined?(current_user) ? current_user : nil
    avi = avatar_for(user, click_to_mention:, default_image:, **(options[:avatar] || {}))

    klasses = ["mention"]
    klasses << %w[mention--admin tooltipped tooltipped--n] if user&.auditor? && !options[:disable_tooltip]
    klasses << %w[mention--current-user tooltipped tooltipped--n] if viewer && (user&.id == viewer.id) && !options[:disable_tooltip]
    klasses << %w[badge bg-muted ml0] if comment_mention
    klasses << options[:class] if options[:class]
    klass = klasses.uniq.join(" ")

    aria_label = if options[:aria_label]
                   options[:aria_label]
                 elsif user.nil?
                   "No user found"
                 elsif user.id == viewer&.id
                   current_user_flavor_text.sample
                 elsif user.admin?
                   "#{user.name} is an admin"
                 elsif user.auditor?
                   "#{user.name} is an auditor"
                 end

    content = if user&.auditor? && !options[:hide_avatar]
                bolt = inline_icon "admin-badge", size: 20
                avi + bolt + name
              elsif options[:hide_avatar]
                name
              else
                avi + name
              end

    # Authz.for, not allowed_to?: mentions also render outside a controller
    # (MarkdownService, mailers).
    viewer_authz = Authz.for(viewer)
    if user && viewer_authz.allowed_to?(:view_admin_menu?, user) && !options[:disable_admin_menu]
      button = content_tag(
        :span,
        content,
        class: "menu__toggle menu__toggle--arrowless overflow-visible mention__menu-btn",
        data: {
          "menu-target": "toggle",
          action: "contextmenu->menu#toggle click->menu#toggle"
        },
      )

      aria_label = [aria_label, "Click for admin tools"].compact.join(" | ")

      if viewer_authz.allowed_to?(:impersonate?, user) && user != viewer && !current_session&.impersonated?
        impersonate_item = link_to(
          safe_join([inline_icon("spy", size: 16), content_tag(:span, "Impersonate", class: "ml1")]),
          impersonate_user_path(user.id),
          class: "menu__item menu__item--icon menu__action",
          data: { turbo_method: :post, turbo_confirm: "Impersonate #{user.name}?" }
        )
      end

      # Menu content items
      menu_items = safe_join([
                               mail_to(
                                 user.email,
                                 safe_join([inline_icon("email", size: 16), content_tag(:span, "Email", class: "ml1")]),
                                 class: "menu__item menu__item--icon menu__action"
                               ),
                               #  copy to clipboard
                               content_tag(
                                 :span,
                                 safe_join([inline_icon("copy", size: 16), content_tag(:span, "Copy email", class: "ml1", data: { clipboard_target: "label" })]),
                                 class: "menu__item menu__item--icon menu__action",
                                 data: { controller: "clipboard", action: "click->clipboard#copy", clipboard_text_value: user.email, clipboard_confirm_text_value: "Copied!" }
                               ),
                               impersonate_item,
                               content_tag(
                                 :span,
                                 nil,
                                 class: "menu__divider"
                               ),
                               content_tag(
                                 :span,
                                 safe_join([inline_icon("settings", size: 16), content_tag(:span, "Settings", class: "ml1")]),
                                 data: { controller: "new-window", action: "click->new-window#open", new_window_url_value: admin_user_path(user) },
                                 class: "menu__item menu__item--icon menu__action", rel: "noopener"
                               )
                             ])

      # A mention is often rendered inside a link (a document card, a card
      # charge's spender), and HTML doesn't nest links: the browser would close
      # the outer one at the menu's first link and spill the items onto the page.
      # A <template> keeps them out of the page until the menu opens.
      menu_content = content_tag(
        :template,
        content_tag(:span, menu_items, class: "menu__content menu__content--2 menu__content--compact h5"),
        data: { "menu-target": "content" }
      )

      menu_wrapper = content_tag(
        :span,
        button + menu_content,
        data: { controller: "menu", "menu-placement-value": "bottom-start" },
        class: "mention__menu"
      )

      content = menu_wrapper
    end

    content_tag :span, content, class: klass, 'aria-label': aria_label
  end

  def admin_tool(class_name = "", element = "div", override_pretend: false, **options, &block)
    rule = override_pretend ? :view_admin_tools_while_pretending? : :view_admin_tools?
    return unless Authz.for(current_user).allowed_to?(rule, :staff)

    concat content_tag(element, class: "admin-tools #{class_name}", **options, &block)
  end

  def admin_tool_if(condition, *args, **options, &block)
    # If condition is false, it displays the content for ALL users. Otherwise,
    # it's only visible to admins.
    yield and return unless condition

    admin_tool(*args, **options, &block)
  end

  def creator_bar(object, **options)
    creator = if defined?(object.creator)
                object.creator
              elsif defined?(object.sender)
                object.sender
              else
                object.user
              end
    mention = user_mention(creator, default_name: "Anonymous user", **options)
    content_tag :div, class: "comment__name" do
      mention + relative_timestamp(object.created_at, prefix: options[:prefix], class: "h5 muted")
    end
  end

  def user_birthday?(user = current_user)
    user&.birthday?
  end

  def onboarding_gallery
    [
      {
        image: "https://cdn.hackclub.com/019c256a-97ad-793a-b693-d6f96a08a1f5/image.png",
        url: "https://hcb.hackclub.com/zephyr",
        overlay_color: "#802434",
      },
      {
        image: "https://cdn.hackclub.com/019c256a-9d96-7c2f-a22c-f02c10edafd4/image.png",
        url: "https://hcb.hackclub.com/the-charlotte-bridge",
        overlay_color: "#805b24",
      },
      {
        image: "https://cdn.hackclub.com/019c2570-ee44-7e7a-973c-d2f41ca05fdf/image.png",
        url: "https://hcb.hackclub.com/windyhacks",
        overlay_color: "#807f0a",
      },
      {
        image: "https://cdn.hackclub.com/019c2570-efbc-719f-8d62-d1d42e83ca8c/image.png",
        url: "https://hcb.hackclub.com/the-innovation-circuit",
        overlay_color: "#22806c",
        object_position: "center"
      },
      {
        image: "https://cdn.hackclub.com/019c2570-e0d4-7bd8-9e83-4bd8843410f2/image.png",
        url: "https://hcb.hackclub.com/zephyr",
        overlay_color: "#3c7d80",
        object_position: "center"
      },
      {
        image: "https://cdn.hackclub.com/019c256a-9bd8-7712-9211-0cad87140bb0/image.png",
        url: "https://hcb.hackclub.com/hackpenn",
        overlay_color: "#225c80",
      },
      {
        image: "https://cdn.hackclub.com/019c256b-bbf2-7c93-96f7-072136636b4e/image.png",
        url: "https://hcb.hackclub.com/wild-wild-west",
        overlay_color: "#6c2280",
      },
      {
        image: "https://cdn.hackclub.com/019c256a-aabc-7a58-8893-9ba27d59a656/image.png",
        url: "https://hcb.hackclub.com/assemble",
        overlay_color: "#802434",
      }
    ]
  end

  # Renders a social-proof sentence about a list of teammates.
  # Example: "Maya, Eli, and 3 others are on this team"
  # When team_label is given, inserts "from <team_label>" before the verb.
  def team_community_sentence(users:, total:, singular_suffix:, plural_suffix:, team_label: nil)
    names = users.map(&:first_name)
    leftover = total - users.size
    list = case names.size
           when 1
             leftover.zero? ? names[0] : "#{names[0]} and #{pluralize(leftover, 'other')}"
           when 2
             leftover.zero? ? "#{names[0]} and #{names[1]}" : "#{names[0]}, #{names[1]}, and #{pluralize(leftover, 'other')}"
           else
             extras = leftover + (names.size - 2)
             "#{names[0]}, #{names[1]}, and #{pluralize(extras, 'other')}"
           end
    prefix = team_label ? "#{list} from #{team_label}" : list
    "#{prefix} #{total > 1 ? plural_suffix : singular_suffix}"
  end

  # Contact details in activity feeds. Activities are broadcast to every admin,
  # so only the user they're about sees their own emails in full.
  def activity_email(email, activity:, viewer:)
    return email if viewer.present? && viewer == activity.recipient

    "…@#{email.to_s.split("@").last}"
  end

  def masked_phone_number(last_four)
    "••• #{last_four}"
  end

  # "your" for the user the activity is about, "their" when they did it
  # themself, and "Jane Doe's" when someone else (an admin) did it to them.
  def activity_recipient_possessive(activity, viewer:)
    return "your" if viewer.present? && viewer == activity.recipient
    return "their" if activity.owner == activity.recipient

    "#{activity.recipient&.name || "a user"}'s"
  end

  def activity_recipient_security_path(activity, viewer:)
    viewer == activity.recipient ? settings_security_path : security_user_path(activity.recipient)
  end

  private

  def get_user_color(id)
    alphabet = ("A".."Z").to_a
    colors = ["ec3750", "ff8c37", "f1c40f", "33d6a6", "5bc0de", "338eda"]
    colors[id.to_i % colors.length] || colors.last
  end
end
