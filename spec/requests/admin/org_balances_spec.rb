# frozen_string_literal: true

require "rails_helper"

RSpec.describe "admin org balance sort and balances page", type: :request do
  let(:admin) { create(:user, :make_admin) }

  before do
    session = create(:user_session, user: admin, verified: true, expiration_at: 1.hour.from_now)
    allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(session)
  end

  def add_item(event, amount_cents, date: Date.current)
    ct = create(:canonical_transaction, amount_cents:, date:, memo: "tx #{amount_cents}")
    create(:canonical_event_mapping, canonical_transaction: ct, event:)
    item = create(:ledger_item, amount_cents:, datetime: date.to_time, canonical_transactions: [ct])
    Ledger::Mapping.create!(ledger: event.ledger, ledger_item: item, on_primary_ledger: true)
  end

  let!(:rich) { create(:event, name: "Rich org", created_at: Date.new(2023, 1, 1)) }
  let!(:poor) { create(:event, name: "Poor org", created_at: Date.new(2023, 1, 1)) }
  let!(:empty) { create(:event, name: "Empty org", created_at: Date.new(2023, 1, 1)) }
  let!(:negative) { create(:event, name: "Negative org", created_at: Date.new(2023, 1, 1)) }
  let!(:tag) { EventTag.create!(name: "Taggy") }

  before do
    add_item(rich, 10_000, date: Date.new(2024, 1, 15))
    add_item(rich, -2_000, date: Date.new(2024, 3, 1))
    add_item(poor, 500)
    add_item(negative, -700)
    rich.event_tags << tag
    empty.event_tags << tag
  end

  it "sorts by balance in SQL" do
    get "/admin/events", params: { sort_by: "balance_desc" }
    expect(response).to have_http_status(:ok)
    expect(rich.balance_v2_cents).to eq(8_000)
    order = [rich, poor, empty, negative].map(&:id)
    expect(controller.instance_variable_get(:@events).map(&:id)).to eq(order)

    get "/admin/events", params: { sort_by: "balance_asc" }
    expect(controller.instance_variable_get(:@events).map(&:id)).to eq(order.reverse)
  end

  it "sorts by balance with a search and a tag filter" do
    get "/admin/events", params: { sort_by: "balance_desc", q: "org", tagged_with: tag.id }
    expect(response).to have_http_status(:ok)
    expect(controller.instance_variable_get(:@events).map(&:id)).to eq([rich.id, empty.id])
    expect(controller.instance_variable_get(:@count)).to eq(2)
  end

  it "renders balances with a tag filter and balance sort" do
    get "/admin/balances", params: { sort_by: "balance_desc", tagged_with: tag.id }
    expect(response).to have_http_status(:ok)
    data = controller.instance_variable_get(:@data)
    expect(data.map { |d| d["ID"] }).to eq([rich.id, empty.id])
  end

  it "exports the sorted CSV" do
    get "/admin/events.csv", params: { sort_by: "balance_asc" }
    expect(response).to have_http_status(:ok)
    expect(response.body.lines.size).to be >= 4
  end

  it "renders balances with sums matching the per-org methods" do
    get "/admin/balances", params: { sort_by: "balance_desc" }
    expect(response).to have_http_status(:ok)
    data = controller.instance_variable_get(:@data).index_by { |d| d["ID"] }
    [rich, poor, empty, negative].each do |e|
      expect(data[e.id][:current_balance]).to eq(ApplicationController.helpers.render_money(e.balance_v2_cents))
      expect(data[e.id][:total_expenses]).to eq(ApplicationController.helpers.render_money(e.settled_outgoing_balance_cents))
      expect(data[e.id][:total_income]).to eq(ApplicationController.helpers.render_money(e.settled_incoming_balance_cents))
    end
  end

  it "renders balances for a date range and monthly breakdown" do
    sd = Date.new(2024, 1, 1).beginning_of_day
    ed = Date.new(2024, 2, 1).end_of_day
    get "/admin/balances", params: { start_date: "2024-01-01", end_date: "2024-02-01", monthly_breakdown: "1", tagged_with: tag.id }
    expect(response).to have_http_status(:ok)
    data = controller.instance_variable_get(:@data).index_by { |d| d["ID"] }
    expect(data.keys).to match_array([rich.id, empty.id])
    expect(data[rich.id][:current_balance]).to eq(ApplicationController.helpers.render_money(rich.balance_v2_cents(start_date: sd, end_date: ed)))
    expect(data[rich.id][:total_income]).to eq(ApplicationController.helpers.render_money(10_000))
    expect(data[rich.id][:total_expenses]).to eq(ApplicationController.helpers.render_money(0))
    expect(data[rich.id][:tags]).to eq("Taggy")

    get "/admin/balances.csv", params: { start_date: "2024-01-01", end_date: "2024-02-01" }
    expect(response).to have_http_status(:ok)
  end
end
