# frozen_string_literal: true

module Authz
  # Checks for code outside controllers:
  #
  #   Authz.for(user).allowed_to?(:show?, event)
  #   Authz.for(nil).authorize!(org, to: :show?, namespace: Api::V3)
  def self.for(user, api: nil, user_session: nil) = Checker.new(user:, api:, user_session:)
end
