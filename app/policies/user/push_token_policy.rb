# frozen_string_literal: true

class User::PushTokenPolicy < ApplicationPolicy
  # Anyone with it can send notifications to the device
  secret :token

end
