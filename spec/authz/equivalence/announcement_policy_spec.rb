# frozen_string_literal: true

require "rails_helper"

RSpec.describe AnnouncementPolicy, type: :policy do
  authz_equivalence org: { "live" => -> { authz_org }, "demo" => -> { authz_org(:demo_mode) } } do |event, user|
    system_user = User.find_by(id: User::SYSTEM_USER_ID) || create(:user, id: User::SYSTEM_USER_ID)
    other = create(:user)

    records = {
      "published, someone else's"       => Announcement.new(event:, author: other, aasm_state: "published"),
      "draft, someone else's"           => Announcement.new(event:, author: other),
      "draft, by HCB"                   => Announcement.new(event:, author: system_user),
      # Transparency opens nothing to people outside the org.
      "draft, another org, transparent" => Announcement.new(event: create(:event, is_public: true), author: other),
    }
    records["draft, the persona's"] = Announcement.new(event:, author: user) if user
    records
  end
end
