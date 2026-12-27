# frozen_string_literal: true

class Event::FollowPolicy < ApplicationPolicy
  def create? = user == record.user
  def destroy? = user == record.user || manager?

end
