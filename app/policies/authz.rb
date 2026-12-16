# frozen_string_literal: true

module Authz
  # Checks for code outside controllers:
  #
  #   Authz.for(user).allowed_to?(:show?, event)
  #   Authz.for(nil).authorize!(org, to: :show?, namespace: Authz::Api)
  def self.for(user, api: nil) = Checker.new(user:, api:)
end
