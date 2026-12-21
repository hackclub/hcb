# frozen_string_literal: true

# == Schema Information
#
# Table name: user_push_tokens
#
#  id               :bigint           not null, primary key
#  token_bidx       :string           not null
#  token_ciphertext :text             not null
#  created_at       :datetime         not null
#  updated_at       :datetime         not null
#  application_id   :bigint
#  user_id          :bigint           not null
#
# Indexes
#
#  index_user_push_tokens_on_application_id  (application_id)
#  index_user_push_tokens_on_token_bidx      (token_bidx) UNIQUE
#  index_user_push_tokens_on_user_id         (user_id)
#
# Foreign Keys
#
#  fk_rails_...  (application_id => oauth_applications.id) ON DELETE => cascade
#  fk_rails_...  (user_id => users.id)
#
class User
  # A device that gets push notifications through Expo's push service. Apps like HCB Mobile register one after sign in.
  class PushToken < ApplicationRecord
    has_encrypted :token
    blind_index :token

    include Hashid::Rails
    hashid_config salt: ""
    include PublicIdentifiable
    set_public_id_prefix :psh

    belongs_to :user
    belongs_to :application, class_name: "Doorkeeper::Application", optional: true # the app that registered it

    validates :token, presence: true, uniqueness: true, format: { with: /\AExpo(nent)?PushToken\[[^\[\]\s]+\]\z/, message: "must be an Expo push token" }

    # A device has one token, so when someone else signs in on it, the token becomes theirs.
    def self.register!(token:, user:, application:)
      push_token = find_or_initialize_by(token:)
      push_token.update!(user:, application:)
      push_token
    rescue ActiveRecord::RecordNotUnique
      # The app registered it twice at once
      retry
    end

    # Whether the user is still signed in to the app that registered this. Checked right before sending, so signing out,
    # revoking the app's access and locking the account all stop notifications. API tokens expire after two hours but can
    # be refreshed until they're revoked, so expired ones count.
    def signed_in?
      user.api_tokens.not_revoked.exists?(application_id:)
    end

    # `result` is a push ticket or a push receipt from Expo with the status "error".
    def handle_delivery_error!(result)
      error = result.dig("details", "error")
      return destroy! if error == ExpoPushService::DEVICE_NOT_REGISTERED

      # Expo's message can contain the token, so it's left out
      Rails.error.unexpected("Expo couldn't deliver a push notification", context: { push_token_id: id, error: })
    end

  end

end
