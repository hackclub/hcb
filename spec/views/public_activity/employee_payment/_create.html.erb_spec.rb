# frozen_string_literal: true

require "rails_helper"

RSpec.describe "public_activity/employee_payment/_create" do
  let(:event) { create(:event, name: "Hack Club Robotics") }
  let(:worker) { create(:user, full_name: "Orpheus Dino") }
  let(:employee) { Employee.create!(event:, entity: worker) }
  let(:payment) { employee.payments.create!(title: "March Workshop Hours", amount_cents: 50_00) }
  let(:activity) do
    PublicActivity::Activity.create!(
      trackable: payment,
      key: "employee_payment.create",
      owner: worker,
      event_id: event.id
    )
  end

  it "renders without raising a missing employee_payment_path error and links to the employee" do
    viewer = create(:user, :make_auditor)
    html = ApplicationController.render(
      partial: "public_activity/activity",
      formats: [:html],
      locals: { activity: activity.reload, current_user: viewer }
    )
    page = Nokogiri::HTML(html)

    expect(page.text.squish).to include("submitted an invoice titled March Workshop Hours")
    link = page.at_css("i a")
    expect(link["href"]).to eq(employee_path(employee))
  end
end
