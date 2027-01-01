# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Transfer form labels", type: :request do
  let_it_be(:user) { create(:user) }
  let_it_be(:event) { create(:event, :with_positive_balance) }

  before do
    create(:organizer_position, user:, event:, role: :manager, first_time: false)
    session = create(:user_session, user:, verified: true, expiration_at: 1.hour.from_now)
    allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(session)
  end

  # Text of every label in `form` that neither wraps a field nor points at exactly one
  def unlabelled(form)
    form.css("label").reject { |label|
      label.at_css("input, select, textarea") || (label["for"] && form.document.css("[id='#{label["for"]}']").one?)
    }.map { |label| label.text.squish }
  end

  def form(action)
    Nokogiri::HTML(response.body).css("form[action='#{action}']").sole
  end

  it "ties every label on the ACH form to a field" do
    get new_event_ach_transfer_path(event)

    expect(unlabelled(form(event_ach_transfers_path(event)))).to be_empty
  end

  it "ties every label on the check form to a field" do
    get new_event_increase_check_path(event)

    expect(unlabelled(form(event_increase_checks_path(event)))).to be_empty
  end

  it "ties every label on the wire form to a field" do
    get new_event_wire_path(event)

    expect(unlabelled(form(event_wires_path(event)))).to be_empty
  end

  it "points the invite form's spending controls label at its switch" do
    get event_team_path(event)

    invite = form(event_organizer_position_invites_path(event))
    label = invite.css("label").find { |l| l.text.include?("Spending controls") }
    expect(invite.css("[id='#{label["for"]}']").sole["name"]).to eq("organizer_position_invite[enable_controls]")
  end
end
