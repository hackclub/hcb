# frozen_string_literal: true

require "rails_helper"

RSpec.describe MailboxAddressPolicy, type: :policy do
  authz_equivalence do |_event, user|
    records = { "someone else's address" => MailboxAddress.new(user: create(:user)) }
    records["the persona's own address"] = MailboxAddress.new(user:) if user
    records
  end
end
