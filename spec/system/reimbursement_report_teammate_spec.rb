# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Starting a reimbursement report for a teammate", type: :system do
  let(:user) { create(:user, full_name: "Fiona Hackworth", phone_number: "+18556254225") }
  let(:event) { create(:event) }
  let!(:alice) { create(:user, full_name: "Alice Adams").tap { |u| create(:organizer_position, user: u, event:) } }
  let!(:zed) { create(:user, full_name: "Zed Zimmerman").tap { |u| create(:organizer_position, user: u, event:) } }

  def email_field = find("#reimbursement_report_email", visible: :all)

  before do
    create(:organizer_position, user:, event:, role: :manager, first_time: false)
    sign_in(user)
    visit event_reimbursements_path(event)
    first("[data-modal=create_reimbursement_report]").click
    fill_in "Report name", with: "Robotics trip"
  end

  it "starts on the first teammate and creates the report for whoever is picked" do
    find("label[for=reimbursement_report_for_organizer]").click

    picker = find("#reimbursement_report_user_email")
    expect(picker.value).to eq("Alice Adams")
    expect(email_field.value).to eq(alice.email)

    picker.fill_in(with: "zim")
    expect(page).to have_css("[role=option].combobox__option--navigated", text: "Zed Zimmerman")
    picker.send_keys(:enter)
    expect(email_field.value).to eq(zed.email)

    click_on "Start report"

    expect(page).to have_text("Robotics trip")
    expect(event.reimbursement_reports.sole.user).to eq(zed)
  end
end
