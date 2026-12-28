# frozen_string_literal: true

# The approve and deny buttons on the OAuth consent page submit to HCB, which
# answers with a redirect to the app's callback. Browsers check that redirect
# against `form-action` too, so with only 'self' there (see
# config/initializers/secure_headers.rb) sign-in stops at the last step once
# CSP_ENFORCE is on. This adds the one callback Doorkeeper has just checked
# for this request, and nothing wider.
module OauthCallbackFormAction
  # What `form-action` needs for a callback: the site for a web address, the
  # scheme for an app's own (cursor://, hcb://).
  def self.source_for(redirect_uri)
    uri = URI.parse(redirect_uri.to_s)
    scheme = uri.scheme.to_s.downcase

    case scheme
    when "http", "https"
      # CSP has no way to name an IPv6 address, so http://[::1] stays blocked.
      return if uri.host.blank? || uri.host.start_with?("[")

      "#{scheme}://#{uri.host.downcase}#{":#{uri.port}" unless uri.port == uri.default_port}"
    when "", "urn" # urn:ietf:wg:oauth:2.0:oob shows the code on a page instead
      nil
    else
      "#{scheme}:"
    end
  rescue URI::InvalidURIError
    nil
  end

  private

  # Only reached once the request, callback included, has passed Doorkeeper's checks.
  def render_success
    source = OauthCallbackFormAction.source_for(pre_auth.redirect_uri)
    append_content_security_policy_directives(form_action: [source]) if source
    super
  end
end
