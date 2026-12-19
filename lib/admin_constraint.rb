# frozen_string_literal: true

# Used to restrict access of Sidekiq and other admin tools to admins. See routes.rb for more info.
class AdminConstraint < SessionUserConstraint
  def self.allowed?(user)
    user.admin?
  end

end
