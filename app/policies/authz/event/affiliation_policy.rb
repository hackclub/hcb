# frozen_string_literal: true

class Authz::Event::AffiliationPolicy < Authz::ApplicationPolicy
  # create? is asked about the org or application; the rest about an affiliation on one.
  def create? = admin_or_owner?(record)
  def update? = staff?(:write) || admin_or_owner?(record.affiliable)
  def destroy? = staff?(:write) || admin_or_owner?(record.affiliable)

  private

  def admin_or_owner?(affiliable)
    return true if staff?(:write)
    return manager?(affiliable) if affiliable.is_a?(Event)

    # Signed out, `user` is nil, and so is the user of an application that has none.
    affiliable.is_a?(Event::Application) && user.present? && user == affiliable.user
  end

end
