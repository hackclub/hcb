# frozen_string_literal: true

require "rails_helper"

RSpec.describe DiscordPolicy, type: :policy do
  linking = "anyone may link their Discord account"

  authz_equivalence(
    uncovered: %i[create_link? link? setup? unlink_user? unlink_user_action?].index_with { linking },
  ) { |event| { "the org" => event, "no org yet" => nil } }
end
