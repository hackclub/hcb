# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Searching an organization's contractors", type: :request do
  let(:reader) { create(:user) }
  let(:event) { create(:event, name: "Robotics Club") }
  let(:rob) { create(:user, full_name: "Rob Smith", email: "smith@example.com") }
  let(:grace) { create(:user, full_name: "Grace Hopper", email: "hopper@example.com", phone_number: "+18025551234") }

  before do
    create(:organizer_position, event:, user: reader, role: :reader)
    [rob, grace].each { |user| Employee.create!(event:, entity: user) }
    Employee.create!(event: create(:event), entity: create(:user, full_name: "Rob Elsewhere"))

    Flipper.enable(:payroll_2025_02_13, event)
    session = create(:user_session, user: reader, expiration_at: 1.hour.from_now)
    allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(session)
  end

  def results(q)
    get event_employees_path(event), params: { q: }
    expect(response).to have_http_status(:ok)
    ["Rob Smith", "Grace Hopper", "Rob Elsewhere"].select { |name| response.body.include?(name) }
  end

  it "matches this organization's contractors by name or email" do
    expect(results("rob")).to eq(["Rob Smith"])
    expect(results("hopper@example")).to eq(["Grace Hopper"])
  end

  it "doesn't reveal phone numbers or user ids the page never shows" do
    expect(results("+1802555")).to be_empty
    expect(results(grace.id.to_s)).to be_empty
  end

  it "doesn't return everyone when the query matches the organization or is a wildcard" do
    expect(results("robotics")).to be_empty
    expect(results("%")).to be_empty
  end
end
