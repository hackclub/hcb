# frozen_string_literal: true

module Admin
  # Admins review transfers in a popover, so approving or rejecting one goes back to
  # wherever the admin came from, with the popover closed.
  module ReviewRedirect
    extend ActiveSupport::Concern

    private

    def redirect_after_review(fallback, **options)
      redirect_to(url_from(referer_without_popover) || fallback, **options)
    end

    # The popover records itself in the page's `popover` query param, so going
    # back to the unchanged referer would reopen the screen just reviewed.
    def referer_without_popover
      return if request.referrer.blank?

      uri = URI.parse(request.referrer)
      query = Rack::Utils.parse_query(uri.query).except("popover")
      uri.query = query.presence && Rack::Utils.build_query(query)
      uri.to_s
    rescue URI::InvalidURIError
      nil
    end

  end
end
