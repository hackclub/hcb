# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Event ledger live updates", type: :request do
  let(:event) { create(:event, is_public: true) }
  let(:user) { create(:user) }

  def sign_in_as(user)
    allow_any_instance_of(SessionsHelper)
      .to receive(:find_current_session)
      .and_return(create(:user_session, user:, expiration_at: 1.hour.from_now))
  end

  def page_html = Nokogiri::HTML5(response.body)

  def stream_sources = page_html.css("turbo-cable-stream-source").map { |source| source["signed-stream-name"] }

  def rows_container = page_html.at_css("##{ActionView::RecordIdentifier.dom_id(event.ledger, :items)}")

  context "for a member" do
    before do
      create(:organizer_position, event:, user:)
      sign_in_as(user)
    end

    it "subscribes to the ledger's items" do
      get event_ledger_path(event)

      expect(response).to have_http_status(:ok)
      expect(stream_sources).to include(Turbo::StreamsChannel.signed_stream_name([event.ledger, :items]))
    end

    # ledger_stream_controller.js fetches this again, so it has to be the
    # filtered page the rows came from
    it "tells the rows which request rendered them" do
      get event_ledger_path(event, q: "coffee"), headers: { "Turbo-Frame" => ActionView::RecordIdentifier.dom_id(event.ledger) }

      expect(rows_container["data-controller"]).to eq("ledger-stream")
      expect(rows_container["data-ledger-stream-url-value"]).to eq(event_ledger_path(event, q: "coffee"))
      expect(rows_container["data-ledger-stream-frame-value"]).to eq(ActionView::RecordIdentifier.dom_id(event.ledger))
    end

    it "keys each row by its item" do
      item = create(:ledger_item, custom_memo: "Coffee")
      Ledger::Mapping.create!(ledger: event.ledger, ledger_item: item, on_primary_ledger: true)
      item.update_columns(status: "settled", amount_cents: -500, ct_count: 1)

      get event_ledger_path(event)

      expect(rows_container.at_css("tr[data-ledger-row='#{item.hashid}']")).to be_present
    end

    it "still subscribes while the ledger is empty, so its first item can appear" do
      get event_ledger_path(event)

      expect(rows_container.at_css("tbody")).to be_nil
      expect(rows_container["data-controller"]).to eq("ledger-stream")
    end
  end

  # Every signed-out reader of a transparent organization would fetch the page
  # again on every change
  it "doesn't subscribe a signed-out reader" do
    get event_ledger_path(event)

    expect(response).to have_http_status(:ok)
    expect(stream_sources).not_to include(Turbo::StreamsChannel.signed_stream_name([event.ledger, :items]))
    expect(page_html.at_css("[data-controller='ledger-stream']")).to be_nil
  end
end
