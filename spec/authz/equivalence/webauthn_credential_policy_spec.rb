# frozen_string_literal: true

require "rails_helper"

RSpec.describe WebauthnCredentialPolicy, type: :policy do
  authz_equivalence do |_event, user|
    records = { "someone else's key" => WebauthnCredential.new(user: create(:user)), "a key with no owner" => WebauthnCredential.new }
    records["the persona's own key"] = WebauthnCredential.new(user:) if user
    records
  end
end
