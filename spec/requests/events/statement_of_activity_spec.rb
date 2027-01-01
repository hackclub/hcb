# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Event statement of activity", type: :request do
  let_it_be(:event) { create(:event, activated_at: Date.new(2020, 1, 1)) }
  let_it_be(:user) { create(:user, :make_auditor) }

  before do
    allow_any_instance_of(SessionsHelper)
      .to receive(:find_current_session)
      .and_return(create(:user_session, user:, expiration_at: 1.hour.from_now))
  end

  def shown_range
    Nokogiri::HTML(response.body).css("p").map(&:text).find { |text| text.include?("had a change in net assets") }.squish
  end

  it "shows the last 12 months by default" do
    travel_to Date.new(2026, 6, 15) do
      get event_statement_of_activity_path(event)
    end

    expect(response).to have_http_status(:ok)
    expect(shown_range).to start_with("From June 16, 2025 to June 15, 2026")
    expect(response.body).to include(event_statement_of_activity_path(event, all_time: 1))
    expect(response.body).to include(event_statement_of_activity_path(event, format: :xlsx, start: "2025-06-16"))
  end

  it "starts the default at the activation date for an organization younger than 12 months" do
    event.update!(activated_at: Date.new(2026, 3, 10))

    travel_to Date.new(2026, 6, 15) do
      get event_statement_of_activity_path(event)
    end

    expect(shown_range).to start_with("From March 10, 2026 to June 15, 2026")
  end

  it "shows all time when asked" do
    travel_to Date.new(2026, 6, 15) do
      get event_statement_of_activity_path(event, all_time: 1)
    end

    expect(shown_range).to start_with("From January 1, 2020 to June 15, 2026")
  end

  it "loads a category's transactions for the range shown" do
    rent = create(:canonical_transaction, memo: "OLD RENT", date: Date.new(2021, 5, 1), category_slug: "rent")
    create(:canonical_event_mapping, event:, canonical_transaction: rent)

    travel_to Date.new(2026, 6, 15) do
      get event_statement_of_activity_path(event, all_time: 1)
      frame = Nokogiri::HTML(response.body).at_css("turbo-frame#statement_of_activity_rent")
      expect(frame["src"]).to eq(event_statement_of_activity_path(event, category: "rent", start: "2020-01-01"))

      get frame["src"]
    end

    expect(response.body).to include("OLD RENT")
  end

  it "honors an explicit range" do
    get event_statement_of_activity_path(event, start: "2021-03-01", end: "2021-04-30")

    expect(shown_range).to start_with("From March 1, 2021 to April 30, 2021")
  end

  it "exports all time as XLSX without a range" do
    expect(Event::StatementOfActivity).to receive(:new)
      .with(event, hash_including(start_date_param: nil, end_date_param: nil))
      .and_call_original

    get event_statement_of_activity_path(event, format: :xlsx)

    expect(response).to have_http_status(:ok)
  end
end
