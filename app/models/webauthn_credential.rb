# frozen_string_literal: true

# == Schema Information
#
# Table name: webauthn_credentials
#
#  id                         :bigint           not null, primary key
#  authenticator_type         :integer
#  name                       :string
#  public_key                 :string
#  sign_count                 :integer
#  trusted_as_both_factors_at :datetime
#  created_at                 :datetime         not null
#  updated_at                 :datetime         not null
#  user_id                    :bigint           not null
#  webauthn_id                :string
#
# Indexes
#
#  index_webauthn_credentials_on_user_id      (user_id)
#  index_webauthn_credentials_on_webauthn_id  (webauthn_id) UNIQUE
#
# Foreign Keys
#
#  fk_rails_...  (user_id => users.id)
#
class WebauthnCredential < ApplicationRecord
  belongs_to :user

  enum :authenticator_type, { platform: 0, cross_platform: 1 }

  validates :name, presence: true
  validates :webauthn_id, presence: true
  validates :webauthn_id, uniqueness: true, on: :create
  validates :public_key, presence: true
  validates :sign_count, presence: true

  # Whether this key can satisfy 2FA by itself when it verifies its user, if the
  # user has turned on `use_passkey_as_both_factors`. Never
  # true of a key that was only just added: adding one takes no more than a
  # signed-in session, which mustn't be enough to get past 2FA from then on.
  # See Login#trust_user_verified_credential for how a key earns this.
  def trusted_as_both_factors?
    trusted_as_both_factors_at.present?
  end

  include PublicActivity::Model
  tracked owner: proc{ |controller, record| record.user }, recipient: proc { |controller, record| record.user }, only: [:create, :destroy]

  after_create_commit do
    User::SecurityMailer.security_configuration_changed(user:, change: "Security key \"#{name}\" was added").deliver_later
  end

  after_destroy_commit do
    User::SecurityMailer.security_configuration_changed(user:, change: "Security key \"#{name}\" was removed").deliver_later
  end

end
