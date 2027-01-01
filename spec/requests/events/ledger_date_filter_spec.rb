# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Event ledger date filter", type: :request do
  let_it_be(:event) { create(:event) }
  let_it_be(:user) { create(:user, :make_auditor) }

  before do
    allow_any_instance_of(SessionsHelper)
      .to receive(:find_current_session)
      .and_return(create(:user_session, user:, expiration_at: 1.hour.from_now))
  end

  def mapped_item(**attrs)
    item = create(:ledger_item, **attrs)
    Ledger::Mapping.create!(ledger: event.ledger, ledger_item: item, on_primary_ledger: true)
    item.update_columns(ct_count: 1, status: "settled", **attrs)
    item
  end

  def picker_value(name)
    Nokogiri::HTML(response.body).at_css("[data-controller='date-range-picker'][data-date-range-picker-name-start-value='start']")
            &.[]("data-date-range-picker-initial-#{name}-value")
  end

  # The events and ledgers filter menus, respectively
  %i[event_transactions_list_path event_ledger_path].each do |path|
    describe path do
      # A half-typed date submitted with Enter, or a hand-edited URL
      ["2020-01-0", "2020-13-45", "2020-01", "2020-01-05x", "0024-01-05", "1/5/2024", "not a date"].each do |bad|
        it "ignores an unparseable date (#{bad.inspect}) instead of erroring" do
          get public_send(path, event, start: bad, end: bad)

          expect(response).to have_http_status(:ok)
          expect(picker_value("start")).to eq("")
          expect(picker_value("end")).to eq("")
        end
      end

      it "doesn't carry an ignored date along in the page's filter links and forms" do
        get public_send(path, event, start: "garbage", end: "2024-01-31")

        expect(response.body).not_to include("garbage")
        hidden = Nokogiri::HTML(response.body).css("input[type='hidden']").to_h { |input| [input["name"], input["value"]] }
        if path == :event_ledger_path
          expect(JSON.parse(hidden["query"])).to eq({ "$and" => [{ "datetime" => { "$lt" => "2024-02-01" } }] })
        else
          expect(hidden).to include("end" => "2024-01-31")
        end
      end

      it "prefills the picker with zero-padded dates" do
        get public_send(path, event, start: "2024-1-5", end: "2024-01-31")

        expect(response).to have_http_status(:ok)
        expect(picker_value("start")).to eq("2024-01-05")
        expect(picker_value("end")).to eq("2024-01-31")
      end
    end
  end

  it "filters the ledger to the range, inclusive of both days" do
    mapped_item(amount_cents: 1_00, memo: "before range", datetime: Date.new(2024, 1, 1))
    mapped_item(amount_cents: 2_00, memo: "first day", datetime: Date.new(2024, 1, 2))
    mapped_item(amount_cents: 3_00, memo: "last day", datetime: Date.new(2024, 1, 3).noon)
    mapped_item(amount_cents: 4_00, memo: "after range", datetime: Date.new(2024, 1, 4))

    get event_ledger_path(event, start: "2024-01-02", end: "2024-01-03")

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("first day", "last day")
    expect(response.body).not_to include("before range")
    expect(response.body).not_to include("after range")
  end
end
