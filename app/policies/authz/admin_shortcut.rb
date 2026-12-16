# frozen_string_literal: true

module Authz
  # Admins hold every org role today, through ApplicationPolicy#role? and
  # OrganizerPosition.role_at_least?. With FLAG on for an admin, they don't:
  # they get what a rule grants through staff? and nothing more.
  #
  # With the flag off (shadow mode) the answer stays as it was, but it's also
  # worked out without the shortcut, and any difference goes to AppSignal
  # (namespace "authz", one incident per call site). Inside a policy rule the
  # rule's whole answer is compared, since most rules let staff in anyway.
  module AdminShortcut
    FLAG = :authz_drop_admin_shortcut_2026_12_16

    class Difference < StandardError; end

    # Asked once the user holds no role on the org; true if the shortcut lets
    # them in anyway. The block answers whether the user is an admin.
    def self.grants?(user, event:, role:)
      return false unless yield

      rule = Current.admin_shortcut_rule
      return false if rule&.fetch(:dropped, false) || Flipper.enabled?(FLAG, user)

      if rule
        rule[:used] = true
      else
        report(caller_site, old: true, new: false, user_id: user.id, event_id: event.id, role: role.to_s)
      end
      true
    end

    # Runs a policy rule (the block). If the shortcut decided part of the
    # answer, runs it again without, and reports when the two differ. Rules
    # it calls are compared as part of this one.
    def self.shadow_rule(site, user:, record:)
      return yield if Current.admin_shortcut_rule

      Current.admin_shortcut_rule = state = {}
      result = yield
      return result unless state[:used]

      state[:dropped] = true
      without = begin
        yield.value
      rescue => e
        e.class.name
      end
      report(site, old: result.value, new: without, user_id: user&.id, record: record_tag(record)) unless without == result.value
      result
    ensure
      Current.admin_shortcut_rule = nil if state
    end

    def self.report(site, **tags)
      return unless (Current.admin_shortcut_reported ||= Set.new).add?(site)

      error = Difference.new("#{site} answers #{tags[:old]} with the admin shortcut and #{tags[:new]} without")
      error.set_backtrace(caller)
      Appsignal.report_error(error) do
        Appsignal.set_namespace("authz")
        Appsignal.set_action(site)
        Appsignal.add_tags(site:, **tags)
      end
    end

    OWN_FILES = [__FILE__, Rails.root.join("app/models/organizer_position.rb").to_s].freeze
    ROOT = Rails.root.to_s.freeze

    # The first line of ours that asked, e.g. "app/views/stripe_cards/_card.html.erb:29".
    def self.caller_site
      Thread.each_caller_location do |location|
        path = location.absolute_path || location.path
        relative = path&.start_with?(ROOT) && path.delete_prefix(ROOT).delete_prefix("/")
        next if !relative || relative.start_with?("vendor/") || OWN_FILES.include?(path)

        return "#{relative}:#{location.lineno}"
      end
      "unknown"
    end

    def self.record_tag(record)
      return record.name if record.is_a?(Module)
      return record.class.name unless record.respond_to?(:id)

      "#{record.class.name}##{record.id}"
    end

    private_class_method :report, :caller_site, :record_tag
  end
end
