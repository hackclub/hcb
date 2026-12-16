# frozen_string_literal: true

class Authz::Event::FollowPolicy < Authz::ApplicationPolicy
  def create? = user == record.user
  def destroy? = user == record.user || manager?

end
