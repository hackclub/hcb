# frozen_string_literal: true

require "rails_helper"

RSpec.describe "MCP list_members", type: :request do
  let(:user) { create(:user, full_name: "Fiona Hack") }
  let(:event) { create(:event, name: "Hack Club HQ") }
  let(:token) { create(:api_token, user:, scopes: "mcp") }

  before { add_member(user, event, role: :manager) }

  # The organizer_position factory leaves its invitation pending; a real
  # member's invitation was accepted.
  def add_member(user, event, **attributes)
    position = create(:organizer_position, user:, event:, **attributes)
    position.organizer_position_invite.update!(accepted_at: Time.current)
    position
  end

  def mcp(method, params = {}, token: self.token)
    headers = { "Content-Type" => "application/json", "Accept" => "application/json, text/event-stream" }
    headers["Authorization"] = "Bearer #{token.plaintext_token}" if token
    post("/mcp", params: { jsonrpc: "2.0", id: 1, method:, params: }.to_json, headers:)
    response.parsed_body
  end

  def call_tool(name, arguments = {}, **options)
    mcp("tools/call", { name:, arguments: }, **options)["result"]
  end

  it "lists the organization's members and pending invitations, with emails when asked" do
    teammate = create(:user, full_name: "Orpheus Caesar", email: "orpheus@hackclub.com")
    add_member(teammate, event, role: :manager, is_signee: true)
    create(:organizer_position, user: create(:user), event: create(:event)) # another organization
    removed = add_member(create(:user), event)
    removed.destroy

    invitee = create(:user, full_name: "Dino Saur", email: "dino@hackclub.com")
    invitation = create(:organizer_position_invite, event:, user: invitee, sender: user, role: :member)
    create(:organizer_position_invite, :canceled, event:, user: create(:user))
    create(:organizer_position_invite, :rejected, event:, user: create(:user))
    unnamed = create(:organizer_position_invite, event:, user: create(:user, full_name: nil, email: "secret.handle@example.com"))

    result = call_tool("list_members", { organization_id: event.slug, include_emails: true })

    expect(result["isError"]).to be_falsey
    content = result["structuredContent"]
    expect(content.dig("organization", "id")).to eq(event.public_id)
    expect(content["members"]).to contain_exactly(
      { "slug" => teammate.slug, "name" => "Orpheus Caesar", "email" => "orpheus@hackclub.com", "role" => "manager", "signee" => true, "joined_at" => anything },
      hash_including("slug" => user.slug, "name" => "Fiona Hack", "role" => "manager", "signee" => false)
    )
    expect(content["has_more"]).to be(false)
    expect(content).not_to have_key("next_offset")

    expect(content["pending_invitations"]).to contain_exactly(
      { "id" => invitation.public_id, "invitee_name" => "Dino S", "invitee_email" => "dino@hackclub.com", "role" => "member", "signee" => false, "sent_at" => invitation.created_at.iso8601 },
      { "id" => unnamed.public_id, "invitee_email" => "secret.handle@example.com", "role" => "manager", "signee" => false, "sent_at" => anything }
    )
  end

  it "leaves emails out unless asked for them" do
    teammate = create(:user, full_name: "Orpheus Caesar", email: "orpheus@hackclub.com")
    position = add_member(teammate, event, role: :member)
    invitation = create(:organizer_position_invite, event:, sender: user, role: :member, user: create(:user, full_name: "Dino Saur", email: "dino@hackclub.com"))

    [{}, { include_emails: false }].each do |arguments|
      content = call_tool("list_members", { organization_id: event.public_id, **arguments })["structuredContent"]

      expect(content["members"]).to contain_exactly(
        { "slug" => teammate.slug, "name" => "Orpheus Caesar", "role" => "member", "signee" => false, "joined_at" => position.created_at.iso8601 },
        { "slug" => user.slug, "name" => "Fiona Hack", "role" => "manager", "signee" => false, "joined_at" => anything }
      )
      expect(content["pending_invitations"]).to eq([
                                                     { "id" => invitation.public_id, "invitee_name" => "Dino S", "role" => "member", "signee" => false, "sent_at" => invitation.created_at.iso8601 }
                                                   ])
      expect(response.body).not_to include("orpheus@hackclub.com", "dino@hackclub.com", user.email)
    end
  end

  it "lists invitees whose name has no first or last name to shorten" do
    create(:organizer_position_invite, event:, sender: user, user: create(:user, full_name: "- -"))

    result = call_tool("list_members", { organization_id: event.public_id })

    expect(result["isError"]).to be_falsey
    expect(result.dig("structuredContent", "pending_invitations").sole).to include("invitee_name" => "- -")
  end

  it "shows readers the same as other members" do
    reader = create(:user, full_name: "Reed Only", email: "reed@hackclub.com")
    add_member(reader, event, role: :reader)
    create(:organizer_position_invite, event:, sender: user, user: create(:user, full_name: "Dino Saur", email: "dino@hackclub.com"))
    reader_token = create(:api_token, user: reader, scopes: "mcp")

    content = call_tool("list_members", { organization_id: event.public_id, include_emails: true }, token: reader_token)["structuredContent"]

    expect(content["members"]).to contain_exactly(
      hash_including("name" => "Reed Only", "email" => "reed@hackclub.com", "role" => "reader"),
      hash_including("name" => "Fiona Hack", "email" => user.email, "role" => "manager")
    )
    expect(content["pending_invitations"]).to contain_exactly(hash_including("invitee_name" => "Dino S", "invitee_email" => "dino@hackclub.com"))
  end

  it "pages through members, newest first, with pending invitations on the first page only" do
    invitation = create(:organizer_position_invite, event:, sender: user, user: create(:user))
    newer = Array.new(3) { |i| add_member(create(:user), event, created_at: (i + 1).minutes.from_now) }

    first = call_tool("list_members", { organization_id: event.public_id, limit: 2 })["structuredContent"]
    expect(first["members"].pluck("slug")).to eq([newer[2].user.slug, newer[1].user.slug])
    expect(first).to include("has_more" => true, "next_offset" => 2)
    expect(first["pending_invitations"].pluck("id")).to eq([invitation.public_id])

    second = call_tool("list_members", { organization_id: event.public_id, limit: 2, offset: 2 })["structuredContent"]
    expect(second["members"].pluck("slug")).to eq([newer[0].user.slug, user.slug])
    expect(second["has_more"]).to be(false)
    expect(second).not_to have_key("pending_invitations")
  end

  it "shows a parent organization's members the team but not invitees' emails, as the v4 API does" do
    child = create(:event, parent: event)
    child_member = create(:user, email: "child@hackclub.com")
    add_member(child_member, child)
    create(:organizer_position_invite, event: child, user: create(:user, full_name: "Ivy Tee", email: "ivy@hackclub.com"))

    content = call_tool("list_members", { organization_id: child.public_id, include_emails: true })["structuredContent"]

    expect(content["members"]).to contain_exactly(hash_including("slug" => child_member.slug, "email" => "child@hackclub.com"))
    expect(content["pending_invitations"]).to contain_exactly(hash_including("invitee_name" => "Ivy T"))
    expect(content["pending_invitations"].first).not_to have_key("invitee_email")
  end

  it "refuses organizations the user isn't on" do
    other_event = create(:event)
    create(:organizer_position, user: create(:user), event: other_event)

    result = call_tool("list_members", { organization_id: other_event.public_id })

    expect(result["isError"]).to be(true)
    expect(result.dig("content", 0, "text")).to eq("You don't have permission to do that.")
  end

  it "refuses people who've been removed from the organization" do
    OrganizerPosition.find_by!(user:, event:).destroy

    result = call_tool("list_members", { organization_id: event.public_id })

    expect(result["isError"]).to be(true)
    expect(result.dig("content", 0, "text")).to eq("You don't have permission to do that.")
  end

  it "gives admins no extra access" do
    user.update!(access_level: :admin)
    other_event = create(:event)

    result = call_tool("list_members", { organization_id: other_event.public_id })

    expect(result["isError"]).to be(true)
    expect(result.dig("content", 0, "text")).to eq("You don't have permission to do that.")
  end

  it "says when the organization doesn't exist" do
    result = call_tool("list_members", { organization_id: "org_nope" })

    expect(result["isError"]).to be(true)
    expect(result.dig("content", 0, "text")).to start_with("Not found.")
  end
end
