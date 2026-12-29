# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Event ledger export menu", type: :request do
  let_it_be(:event) { create(:event) }
  let_it_be(:user) { create(:user) }

  before_all do
    create(:organizer_position, user:, event:, role: :member)
  end

  before do
    allow_any_instance_of(SessionsHelper)
      .to receive(:find_current_session)
      .and_return(create(:user_session, user:, expiration_at: 1.hour.from_now))
  end

  it "offers every export format once the organization has transactions" do
    create(:canonical_event_mapping, event:, canonical_transaction: create(:canonical_transaction))

    get event_ledger_path(event)

    expect(response).to have_http_status(:ok)
    page = Nokogiri::HTML(response.body)
    expect(page.at_css("button[aria-label='Export transactions']")).to be_present

    hrefs = page.css("a").map { |a| a["href"] }
    expect(hrefs).to include(transactions_exports_path(event:, format: :csv))
    expect(hrefs).to include(transactions_exports_path(event:, format: :json))
    expect(hrefs).to include(transactions_exports_path(event:, format: :ledger))
    expect(hrefs).to include(event_statements_path(event))
  end

  it "hides the export menu when there is nothing to export" do
    get event_ledger_path(event)

    expect(response).to have_http_status(:ok)
    expect(response.body).not_to include("Export transactions")
    expect(response.body).not_to include(transactions_exports_path(event:, format: :csv))
  end
end
