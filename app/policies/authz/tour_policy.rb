# frozen_string_literal: true

class Authz::TourPolicy < Authz::ApplicationPolicy
  def mark_complete? = record.tourable.user == user
  def set_step? = record.tourable.user == user

end
