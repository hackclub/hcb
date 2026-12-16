# frozen_string_literal: true

class Authz::DiscordPolicy < Authz::ApplicationPolicy
  # The record is the org, or nil where there is none yet.
  def unlink_server? = manager?
  def create_server_link? = manager?
  def create_link? = true
  def unlink_server_action? = manager?
  def link? = true
  def setup? = true
  def unlink_user? = true
  def unlink_user_action? = true

  private

  def membership_event = record

end
