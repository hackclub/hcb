# frozen_string_literal: true

require "rails_helper"

# Who can change who is on a team: remove people, change roles, invite, and
# approve requests to join. A slip here hands out access to an org's money.
managers = %i[manager parent_manager]

RSpec.describe OrganizerPositionPolicy, type: :policy do
  someone = ->(role, **attributes) { ->(event) { create(:organizer_position, event:, role:, **attributes) } }
  own = ->(event, user) { OrganizerPosition.find_by!(event:, user:) }

  # Removing someone outright is for staff and the org's contract signee.
  describe "destroy? on someone else's position" do
    rule_matrix :destroy?, record: someone.call(:member), web: %i[admin], v4: []
  end

  describe "destroy?, for a contract signee" do
    let(:event) { authz_org }
    let(:position) { create(:organizer_position, event:, role: :member) }

    it "allows the org's signee" do
      signee = create(:organizer_position, event:, role: :manager, is_signee: true).user

      expect(described_class.new(position, user: signee).apply(:destroy?)).to be(true)
    end

    it "denies a signee of the parent org, and of another org" do
      parent_signee = create(:organizer_position, event: event.parent, role: :manager, is_signee: true).user
      other_signee = create(:organizer_position, event: create(:event), role: :manager, is_signee: true).user

      expect(described_class.new(position, user: parent_signee).apply(:destroy?)).to be(false)
      expect(described_class.new(position, user: other_signee).apply(:destroy?)).to be(false)
    end

    it "denies a signee who was removed from the org" do
      removed = create(:organizer_position, event:, role: :manager, is_signee: true).tap(&:destroy).user

      expect(described_class.new(position, user: removed).apply(:destroy?)).to be(false)
    end
  end

  describe "change_position_role? on someone else's position" do
    rule_matrix :change_position_role?, record: someone.call(:member), web: managers + %i[admin], v4: managers
  end

  describe "change_position_role? on a contract signee" do
    rule_matrix :change_position_role?, record: someone.call(:manager, is_signee: true), web: [], v4: []
  end

  describe "change_position_role? on the viewer's own position" do
    rule_matrix :change_position_role?, record: own, personas: %i[reader member manager], web: %i[manager], v4: %i[manager]
  end

  describe "can_request_removal? on someone else's position" do
    rule_matrix :can_request_removal?, record: someone.call(:member), web: managers + %i[admin], v4: managers
  end

  describe "can_request_removal? on the viewer's own position" do
    rule_matrix :can_request_removal?, record: own, personas: %i[reader member manager],
                                       web: %i[reader member manager], v4: %i[reader member manager]
  end

  # v4 needs the matching admin scope, and ignores "pretend not to be admin".
  describe "change_position_role? with an admin:read token" do
    rule_matrix :change_position_role?, record: someone.call(:member), v4_scopes: "read write admin:read", v4: managers
  end

  describe "change_position_role? with an admin:write token" do
    rule_matrix :change_position_role?, record: someone.call(:member), v4_scopes: "read write admin:write",
                                        v4: managers + %i[admin admin_pretending]
  end

  describe "view_allowances? on someone else's position" do
    rule_matrix :view_allowances?, record: someone.call(:member), web: managers + %i[auditor admin], v4: managers
  end

  describe "set_index? and mark_visited? on someone else's position" do
    describe "set_index?" do
      rule_matrix :set_index?, record: someone.call(:member), web: [], v4: []
    end
    describe "mark_visited?" do
      rule_matrix :mark_visited?, record: someone.call(:member), web: [], v4: []
    end
  end

  describe "set_index? and mark_visited? on the viewer's own position" do
    describe "set_index?" do
      rule_matrix :set_index?, record: own, personas: %i[reader member manager], web: %i[reader member manager], v4: %i[reader member manager]
    end
    describe "mark_visited?" do
      rule_matrix :mark_visited?, record: own, personas: %i[reader member manager], web: %i[reader member manager], v4: %i[reader member manager]
    end
  end
end

RSpec.describe OrganizerPositionDeletionRequestPolicy, type: :policy do
  request_for = ->(role) { ->(event) { OrganizerPositionDeletionRequest.new(organizer_position: create(:organizer_position, event:, role:)) } }

  describe "create? for someone else" do
    rule_matrix :create?, record: request_for.call(:member), web: managers + %i[admin], v4: managers
  end

  describe "create? for someone else who already has a request under review" do
    rule_matrix :create?, web: %i[admin], v4: [],
                          record: lambda { |event|
                            position = create(:organizer_position, event:, role: :member)
                            OrganizerPositionDeletionRequest.create!(organizer_position: position, submitted_by: create(:user), reason: "Left the team")
                            OrganizerPositionDeletionRequest.new(organizer_position: position)
                          }
  end

  describe "create? for someone else whose earlier request was closed" do
    rule_matrix :create?, web: managers + %i[admin], v4: managers,
                          record: lambda { |event|
                            position = create(:organizer_position, event:, role: :member)
                            OrganizerPositionDeletionRequest.create!(organizer_position: position, submitted_by: create(:user), reason: "Left the team", closed_at: Time.current)
                            OrganizerPositionDeletionRequest.new(organizer_position: position)
                          }
  end

  describe "create? for someone else whose open request is assigned to an admin" do
    rule_matrix :create?, web: %i[admin], v4: [],
                          record: lambda { |event|
                            position = create(:organizer_position, event:, role: :member)
                            OrganizerPositionDeletionRequest.create!(organizer_position: position, submitted_by: create(:user), reason: "Left the team", assignee: create(:user, :make_admin))
                            OrganizerPositionDeletionRequest.new(organizer_position: position)
                          }
  end

  describe "create? for the viewer" do
    rule_matrix :create?, personas: %i[reader member manager], web: %i[reader member manager], v4: %i[reader member manager],
                          record: ->(event, user) { OrganizerPositionDeletionRequest.new(organizer_position: OrganizerPosition.find_by!(event:, user:)) }
  end

  describe "create? for the viewer, with a request under review" do
    rule_matrix :create?, personas: %i[reader member manager], web: [], v4: [],
                          record: lambda { |event, user|
                            position = OrganizerPosition.find_by!(event:, user:)
                            OrganizerPositionDeletionRequest.create!(organizer_position: position, submitted_by: create(:user), reason: "Left the team")
                            OrganizerPositionDeletionRequest.new(organizer_position: position)
                          }
  end

  describe "create? for the viewer, with an open request assigned to an admin" do
    rule_matrix :create?, personas: %i[reader member manager], web: [], v4: [],
                          record: lambda { |event, user|
                            position = OrganizerPosition.find_by!(event:, user:)
                            OrganizerPositionDeletionRequest.create!(organizer_position: position, submitted_by: create(:user), reason: "Left the team", assignee: create(:user, :make_admin))
                            OrganizerPositionDeletionRequest.new(organizer_position: position)
                          }
  end

  describe "create? for the viewer, whose earlier request was assigned and then closed" do
    rule_matrix :create?, personas: %i[reader member manager], web: %i[reader member manager], v4: %i[reader member manager],
                          record: lambda { |event, user|
                            position = OrganizerPosition.find_by!(event:, user:)
                            OrganizerPositionDeletionRequest.create!(organizer_position: position, submitted_by: create(:user), reason: "Left the team", assignee: create(:user, :make_admin), closed_at: Time.current)
                            OrganizerPositionDeletionRequest.new(organizer_position: position)
                          }
  end

  # A removed position isn't among the org's positions any more.
  describe "create? for someone already removed from the org" do
    rule_matrix :create?, web: %i[admin], v4: [],
                          record: ->(event) { OrganizerPositionDeletionRequest.new(organizer_position: create(:organizer_position, event:, role: :member).tap(&:destroy)) }
  end

  it "create? denies someone already removed from the org asking for their own removal" do
    removed = create(:organizer_position, event: create(:event), role: :member).tap(&:destroy)

    expect(described_class.new(OrganizerPositionDeletionRequest.new(organizer_position: removed), user: removed.user).apply(:create?)).to be(false)
  end

  describe "reading requests" do
    describe "index?" do
      rule_matrix :index?, record: ->(_event) { OrganizerPositionDeletionRequest }, web: %i[auditor admin], v4: []
    end
    describe "show?" do
      rule_matrix :show?, record: request_for.call(:member), web: %i[auditor admin], v4: []
    end
    describe "review?" do
      rule_matrix :review?, record: request_for.call(:member), web: %i[auditor admin], v4: []
    end
    describe "review? on the viewer's own request" do
      rule_matrix :review?, personas: %i[reader member manager], web: [], v4: [],
                            record: ->(event, user) { OrganizerPositionDeletionRequest.new(organizer_position: OrganizerPosition.find_by!(event:, user:), submitted_by: user) }
    end
  end

  describe "working requests" do
    %i[close? open? assign? unassign?].each do |rule|
      describe rule.to_s do
        rule_matrix rule, record: request_for.call(:member), web: %i[admin], v4: []
      end
    end
  end

  describe "with an admin:read token" do
    describe "show?" do
      rule_matrix :show?, record: request_for.call(:member), v4_scopes: "read write admin:read", v4: %i[auditor admin admin_pretending]
    end
    describe "review?" do
      rule_matrix :review?, record: request_for.call(:member), v4_scopes: "read write admin:read", v4: %i[auditor admin admin_pretending]
    end
    describe "close?" do
      rule_matrix :close?, record: request_for.call(:member), v4_scopes: "read write admin:read", v4: []
    end
  end
end

RSpec.describe OrganizerPositionInvitePolicy, type: :policy do
  invite = ->(**attributes) { ->(event) { build(:organizer_position_invite, event:, **attributes) } }
  to_viewer = ->(event, user) { build(:organizer_position_invite, event:, user:) }

  describe "create?" do
    rule_matrix :create?, record: invite.call, web: managers + %i[admin], v4: managers
  end

  describe "cancel?, destroy? and resend?" do
    %i[cancel? destroy? resend?].each do |rule|
      describe rule.to_s do
        rule_matrix rule, record: invite.call, web: managers + %i[admin], v4: managers
      end
    end
  end

  describe "change_position_role?" do
    rule_matrix :change_position_role?, record: invite.call, web: managers + %i[admin], v4: managers
  end

  describe "change_position_role? on a contract signee's invite" do
    rule_matrix :change_position_role?, record: invite.call(is_signee: true, role: :manager), web: [], v4: []
  end

  # Sends a fiscal sponsorship contract in the org's name.
  describe "send_contract?" do
    rule_matrix :send_contract?, record: invite.call, web: %i[admin], v4: []
  end

  describe "send_contract? with an admin:read token" do
    rule_matrix :send_contract?, record: invite.call, v4_scopes: "read write admin:read", v4: []
  end

  describe "an invite to someone else" do
    describe "show?" do
      rule_matrix :show?, record: invite.call, web: %i[auditor admin], v4: []
    end
    describe "view_invite_page?" do
      rule_matrix :view_invite_page?, record: invite.call, web: %i[auditor admin], v4: []
    end
    describe "accept?" do
      rule_matrix :accept?, record: invite.call, web: [], v4: []
    end
    describe "reject?" do
      rule_matrix :reject?, record: invite.call, web: [], v4: []
    end
  end

  describe "an invite to the viewer" do
    everyone = AuthorizationMatrix::PERSONAS - %i[signed_out]

    describe "show?" do
      rule_matrix :show?, record: to_viewer, personas: everyone, web: everyone, v4: everyone
    end
    describe "view_invite_page?" do
      rule_matrix :view_invite_page?, record: to_viewer, personas: everyone, web: everyone, v4: everyone
    end
    describe "accept?" do
      rule_matrix :accept?, record: to_viewer, personas: everyone, web: everyone, v4: everyone
    end
    describe "reject?" do
      rule_matrix :reject?, record: to_viewer, personas: everyone, web: everyone, v4: everyone
    end
    # Being invited doesn't let you manage the invite.
    describe "cancel?" do
      rule_matrix :cancel?, record: to_viewer, personas: %i[outsider reader member], web: [], v4: []
    end
  end
end

RSpec.describe OrganizerPositionInvite::LinkPolicy, type: :policy do
  link = ->(event) { event.organizer_position_invite_links.build(creator: create(:user)) }

  describe "managing invite links" do
    %i[index? new? create? deactivate?].each do |rule|
      describe rule.to_s do
        rule_matrix rule, record: link, web: managers + %i[admin], v4: managers
      end
    end
  end

  describe "a link someone made before they were demoted" do
    rule_matrix :deactivate?, personas: %i[reader member], web: [], v4: [],
                              record: ->(event, user) { event.organizer_position_invite_links.build(creator: user) }
  end
end

RSpec.describe OrganizerPositionInvite::RequestPolicy, type: :policy do
  on_link = ->(event, creator, **attributes) { OrganizerPositionInvite::Link.create!(event:, creator:, **attributes) }
  from_someone = ->(event) { OrganizerPositionInvite::Request.new(link: on_link.call(event, create(:user)), requester: create(:user)) }
  everyone = AuthorizationMatrix::PERSONAS - %i[signed_out]

  # Approving puts the requester on the team.
  describe "approve? someone's request" do
    rule_matrix :approve?, record: from_someone, web: managers + %i[admin], v4: managers
  end

  describe "approve? the viewer's own request" do
    rule_matrix :approve?, personas: %i[outsider reader member], web: [], v4: [],
                           record: ->(event, user) { OrganizerPositionInvite::Request.new(link: on_link.call(event, create(:user)), requester: user) }
  end

  describe "deny? someone's request" do
    rule_matrix :deny?, record: from_someone, web: managers + %i[admin], v4: managers
  end

  describe "deny? the viewer's own request" do
    rule_matrix :deny?, personas: everyone, web: everyone, v4: everyone,
                        record: ->(event, user) { OrganizerPositionInvite::Request.new(link: on_link.call(event, create(:user)), requester: user) }
  end

  describe "create? for the viewer on an active link" do
    rule_matrix :create?, personas: everyone, web: everyone, v4: everyone,
                          record: ->(event, user) { OrganizerPositionInvite::Request.build(link: on_link.call(event, create(:user)), requester: user) }
  end

  describe "create? for the viewer on a deactivated link" do
    rule_matrix :create?, personas: everyone, web: [], v4: [],
                          record: ->(event, user) { OrganizerPositionInvite::Request.build(link: on_link.call(event, create(:user), deactivated_at: Time.current), requester: user) }
  end

  describe "create? for the viewer on an expired link" do
    rule_matrix :create?, personas: everyone, web: [], v4: [],
                          record: lambda { |event, user|
                            expired = on_link.call(event, create(:user), expires_in: 60).tap { it.update_columns(created_at: 1.day.ago) }
                            OrganizerPositionInvite::Request.build(link: expired, requester: user)
                          }
  end

  describe "create? in someone else's name" do
    rule_matrix :create?, record: from_someone, web: [], v4: []
  end
end
