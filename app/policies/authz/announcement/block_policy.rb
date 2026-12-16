# frozen_string_literal: true

class Authz::Announcement::BlockPolicy < Authz::ApplicationPolicy
  def create? = admin_or_manager?
  def show? = admin_or_manager?

  # Only the announcement's author may edit its blocks. We don't keep a
  # history of edits, so if another manager changed the content it would
  # still appear under the original author's name and misattribute their words.
  def edit? = (manager? && record.announcement.author == user) || staff?(:write)
  def update? = edit?

  private

  def admin_or_manager? = staff?(:write) || manager?

end
