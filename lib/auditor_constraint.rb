# frozen_string_literal: true

# Used to restrict access of read-only tools (Blazer, the console audit log,
# the schema endpoint) to auditors. Admins are auditors too. See routes.rb for more info.
class AuditorConstraint < SessionUserConstraint
  def self.allowed?(user_session)
    Authz.for(user_session.user, user_session:).allowed_to?(:open_auditor_engines?, :staff)
  end

end
