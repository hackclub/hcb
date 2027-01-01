# frozen_string_literal: true

require "rails_helper"

RSpec.describe "CheckDepositsController#index", type: :request do
  let_it_be(:event) { create(:event, :with_positive_balance) }
  let_it_be(:user) { create(:user) }

  before do
    create(:organizer_position_invite, :accepted, event:, user:)
    session = create(:user_session, user:, verified: true, expiration_at: 1.hour.from_now)
    allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(session)
  end

  it "shows how many deposits the organization has in the heading" do
    [event, event, create(:event)].each do |deposit_event|
      CheckDeposit.create!(
        event: deposit_event,
        created_by: user,
        amount_cents: 25_00,
        front: { io: file_fixture("receipt.png").open, filename: "front.png", content_type: "image/png" },
        back: { io: file_fixture("receipt.png").open, filename: "back.png", content_type: "image/png" }
      )
    end

    get event_check_deposits_path(event)

    heading = Nokogiri::HTML(response.body).at_css("h1.heading")

    expect(heading.text.squish).to eq("Check deposits 2")
    expect(heading.at_css(".badge").text).to eq("2")
  end

  it "links each deposit to its ledger item" do
    check_deposit = CheckDeposit.create!(
      event:,
      created_by: user,
      amount_cents: 25_00,
      front: { io: file_fixture("receipt.png").open, filename: "front.png", content_type: "image/png" },
      back: { io: file_fixture("receipt.png").open, filename: "back.png", content_type: "image/png" }
    )

    get event_check_deposits_path(event)

    expect(response).to have_http_status(:ok)

    hrefs = Nokogiri::HTML(response.body).css("a.stretched-link").map { |a| a["href"] }

    expect(hrefs).to include(ledger_item_path(check_deposit.reload.ledger_item))
    expect(hrefs).not_to include(hcb_code_path(check_deposit.local_hcb_code))
  end

  it "opens each deposit in the transaction popover" do
    check_deposit = CheckDeposit.create!(
      event:,
      created_by: user,
      amount_cents: 25_00,
      front: { io: file_fixture("receipt.png").open, filename: "front.png", content_type: "image/png" },
      back: { io: file_fixture("receipt.png").open, filename: "back.png", content_type: "image/png" }
    )

    get event_check_deposits_path(event)

    item = check_deposit.reload.ledger_item
    link = Nokogiri::HTML(response.body).at_css("a.stretched-link[href='#{ledger_item_path(item)}']")

    expect(link["data-modal"]).to eq("shared_popover")
    expect(link["data-popover-title"]).to eq("Check deposit of $25.00")
    expect(link["data-popover-src"]).to eq(item.popover_path)
    expect(link["data-popover-state-url"]).to eq(ledger_item_path(item))
  end
end
