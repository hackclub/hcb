# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Form labels", type: :system do
  let_it_be(:user) { create(:user) }
  let_it_be(:event) { create(:event) }

  before do
    create(:organizer_position, user:, event:, role: :manager, first_time: false)
    sign_in(user)
  end

  # `control` is the field the browser picks for a label
  def field_for(label)
    label.evaluate_script("this.control?.form === this.closest('form') ? this.control.name : null")
  end

  it "points the invite link's expiry label at the date in the open menu" do
    visit event_team_path(event)
    click_on "Invite"
    within("#invite_member") { click_on "Create" }

    expect(field_for(find("label", text: "Expires on"))).to eq("expires_on")

    click_on "Continue"
    expect(page).to have_no_field("expires_on")
  end

  it "points the invite's allowance label at its input" do
    visit event_team_path(event)
    click_on "Invite"
    within "#invite_member" do
      find(".field--checkbox--switch .slider").click
      expect(field_for(find("label", text: "Initial allowance amount"))).to eq("organizer_position_invite[initial_control_allowance_amount]")
    end
  end

  it "keeps each join request's spending controls to its own form" do
    link = event.organizer_position_invite_links.create!(creator: user)
    requests = Array.new(2) { OrganizerPositionInvite::Request.create!(link:, requester: create(:user)) }

    requests.each do |request|
      visit event_team_path(event)
      find("[data-modal='approve_invite_request_#{request.hashid}']").click

      within "#approve_invite_request_#{request.hashid}" do
        find(".field--checkbox--switch .slider").click
        expect(find("[name=enable_controls][type=checkbox]", visible: :all)).to be_checked
        expect(field_for(find("label", text: "Initial allowance amount"))).to eq("initial_control_allowance_amount")
      end
    end
  end

  it "points the contractor payment's amount label at its input" do
    Employee.create!(event:, entity: user, gusto_id: "gusto").mark_onboarded!
    visit my_payroll_path
    click_on "Submit invoice"

    expect(field_for(find("#create_employee_payment label", text: "Amount"))).to eq("employee_payment[amount]")
  end

  it "points the mailed check's postal code label at its input" do
    visit settings_payouts_path
    label = find("#add_payout_method_form label", exact_text: "Postal code", visible: :all)

    expect(field_for(label)).to eq("user[payout_method_check][address_postal_code]")
  end
end
