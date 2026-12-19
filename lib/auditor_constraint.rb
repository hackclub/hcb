# frozen_string_literal: true

# Used to restrict access of read-only tools (Blazer, the console audit log,
# the schema endpoint) to auditors. Admins are auditors too. See routes.rb for more info.
class AuditorConstraint < SessionUserConstraint
  def self.allowed?(user)
    user.auditor?
  end

end
