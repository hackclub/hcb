# frozen_string_literal: true

class User
  class UpdateCardLockingJob < ApplicationJob
    queue_as :low
    def perform(user:, unlock_only: false, notify_progress: false, actor: nil)
      ::UserService::UpdateCardLocking.new(user:, unlock_only:, notify_progress:, actor:).run
    end

  end

end
