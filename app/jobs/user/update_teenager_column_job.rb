# frozen_string_literal: true

class User
  class UpdateTeenagerColumnJob < ApplicationJob
    queue_as :low

    def perform
      User.in_batches do |users_relation|
        groups = users_relation.preload(:affiliations).select(:id, :birthday_ciphertext, :teenager).group_by(&:is_teenager?)
        groups.each do |value, users|
          changed_ids = users.reject { |u| u.teenager == value }.map(&:id)
          User.where(id: changed_ids).update_all(teenager: value) if changed_ids.any?
        end
      end
    end

  end

end
