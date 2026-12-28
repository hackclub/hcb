# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin pages give each element its own id", type: :request do
  include_context "card locking charges"

  let(:admin) { create(:user, :make_admin) }

  before do
    allow_any_instance_of(SessionsHelper)
      .to receive(:find_current_session)
      .and_return(create(:user_session, user: admin, expiration_at: 1.hour.from_now))
  end

  # A <template>'s contents aren't in the document until a script clones them.
  def ids(html = response.body)
    Nokogiri::HTML5(html).css("[id]").reject { |element| element.ancestors("template").any? }.map { |element| element[:id] }
  end

  def duplicate_ids(...)
    ids(...).tally.select { |_id, count| count > 1 }.keys
  end

  it "gives each onboarding employee's Gusto ID field its own id" do
    employees = Array.new(2) { Employee.create!(event:, entity: create(:user)) }

    get employees_admin_index_path

    expect(response).to have_http_status(:ok)
    fields = response.parsed_body.css("input[name='gusto_id']")
    expect(fields.map { |field| field[:id] }).to match_array(employees.map { |employee| "gusto_id_employee_#{employee.id}" })
    expect(fields.map { |field| field["aria-label"] }).to all(eq("Gusto ID"))
    expect(duplicate_ids).to be_empty
  end

  it "keeps the suggested Wise mapping's hidden field from taking the select's id" do
    WiseTransfer.create!(
      event:, user: admin, aasm_state: "sent", amount_cents: 100_00, currency: "GBP",
      recipient_country: "GB", recipient_name: "Fiona Hackworth", recipient_email: "fiona@example.com",
      payment_for: "Speaker fee", recipient_birthday: "01/15/1990",
      wise_id: "1234567", wise_recipient_id: "0199a1f0-7c3a-4a0b-9b2e-6d1f8a3c5e47",
      quoted_usd_amount_cents: 130_00, usd_amount_cents: 130_00, sent_at: 1.day.ago
    )
    canonical_transaction = create(:canonical_transaction, amount_cents: -130_00, memo: "WISE INC 1234", transaction_source: create(:raw_plaid_transaction))

    get transaction_admin_path(canonical_transaction)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Suggested Wise mapping")
    expect(response.parsed_body.css("[name='wise_transfer_id']").map(&:name)).to match_array(%w[input select])
    expect(response.parsed_body.css("[id='wise_transfer_id']").map(&:name)).to eq(["select"])
    expect(duplicate_ids).to be_empty
  end

  it "names each organization's balance and raised frames after the organization" do
    events = [event, create(:event)]

    get events_admin_index_path

    expect(response).to have_http_status(:ok)
    frames = response.parsed_body.css("td > turbo-frame[src]")
    expect(frames.size).to eq(8)
    expect(duplicate_ids).to be_empty

    # Turbo only fills a frame from a response that holds a frame with the same id.
    frames.each do |frame|
      get frame[:src]

      expect(response.parsed_body.css("turbo-frame").map { |f| f[:id] }).to eq([frame[:id]])
    end
    expect(frames.map { |frame| frame[:id] }).to include("balance_event_#{events.first.id}", "raised_ytd_event_#{events.last.id}")
  end

  it "gives each organization's groups form its own new group name field" do
    # The organizations table loads each of these frames into a modal of its own.
    frames = [event, create(:event)].map do |organization|
      get event_admin_event_groups_path(organization)
      expect(response).to have_http_status(:ok)
      response.parsed_body.at_css("turbo-frame##{ActionView::RecordIdentifier.dom_id(organization, :event_groups_frame)}").to_html
    end

    expect(duplicate_ids(frames.join)).to be_empty
    expect(Nokogiri::HTML5(frames.join).css("input[name='event[new_event_group_name]']").map { |field| field["aria-label"] }).to eq(["New group name"] * 2)
  end
end
