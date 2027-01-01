# frozen_string_literal: true

# Used to serve the signed-in dashboard at / while signed-out visitors fall
# through to the public marketing home. See routes.rb for usage.
class SignedInConstraint < SessionUserConstraint
  def self.allowed?(_user_session)
    true
  end

end
