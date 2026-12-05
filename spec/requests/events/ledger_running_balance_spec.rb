# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Event ledger running balance", type: :request do
  let(:event) { create(:event) }
  let(:user) { create(:user, :make_auditor, running_balance_enabled: true) }

  before do
    allow_any_instance_of(SessionsHelper)
      .to receive(:find_current_session)
      .and_return(create(:user_session, user:, expiration_at: 1.hour.from_now))
  end

  def mapped_item(**attrs)
    item = create(:ledger_item, **attrs)
    Ledger::Mapping.create!(ledger: event.ledger, ledger_item: item, on_primary_ledger: true)
    # refresh! recomputes memo and amount_cents from canonical transactions,
    # which these items don't have; pin the values and keep the item visible.
    item.update_columns(ct_count: 1, status: "settled", **attrs)
    item
  end

  def running_balance_cells
    Nokogiri::HTML(response.body).css("tr.transaction").map { |row| row.css("td")[4]&.text&.strip }
  end

  it "shows the balance after each item for an auditor with running balances enabled" do
    mapped_item(amount_cents: 10_00, memo: "deposit", datetime: Date.new(2024, 1, 1))
    mapped_item(amount_cents: -3_00, memo: "snacks", datetime: Date.new(2024, 1, 2))

    get event_ledger_path(event)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Running balance")
    expect(running_balance_cells).to eq(["$7.00", "$10.00"])
  end

  it "keeps the balance from the whole ledger when the page is filtered" do
    mapped_item(amount_cents: 10_00, memo: "deposit", datetime: Date.new(2024, 1, 1))
    mapped_item(amount_cents: -3_00, memo: "snacks", datetime: Date.new(2024, 1, 2))

    get event_ledger_path(event, q: "snacks")

    expect(response).to have_http_status(:ok)
    expect(running_balance_cells).to eq(["$7.00"])
  end

  context "when the auditor has not enabled running balances" do
    let(:user) { create(:user, :make_auditor) }

    it "leaves the column out" do
      mapped_item(amount_cents: 10_00, memo: "deposit", datetime: Date.new(2024, 1, 1))

      get event_ledger_path(event)

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("Running balance")
    end
  end

  context "for an organizer" do
    let(:user) { create(:user, running_balance_enabled: true) }

    before { create(:organizer_position, user:, event:, role: :manager) }

    it "leaves the column out" do
      mapped_item(amount_cents: 10_00, memo: "deposit", datetime: Date.new(2024, 1, 1))

      get event_ledger_path(event)

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("Running balance")
    end

    it "preloads the rows' primary mappings only once" do
      mapped_item(amount_cents: 10_00, memo: "deposit", datetime: Date.new(2024, 1, 1))
      mapped_item(amount_cents: -3_00, memo: "snacks", datetime: Date.new(2024, 1, 2))
      queries = []
      track_mappings = ->(event) { queries << event.payload[:sql] if event.payload[:name] == "Ledger::Mapping Load" }

      ActiveSupport::Notifications.subscribed(track_mappings, "sql.active_record") do
        get event_ledger_path(event)
      end

      expect(response).to have_http_status(:ok)
      expect(Nokogiri::HTML5(response.body).css("tr.transaction").size).to eq(2)
      expect(queries.size).to eq(1)
    end

    it "renders tag menu actions only when the row's menu is requested" do
      item = mapped_item(amount_cents: -3_00, memo: "snacks", datetime: Date.new(2024, 1, 2))
      tag = create(:tag, event:, label: "Food")
      item.tags << tag

      get event_ledger_path(event)

      expect(response).to have_http_status(:ok)
      frame_id = "tag_menu_ledger_item_#{item.id}"
      frame = Nokogiri::HTML5(response.body).at_css("template[data-menu-target='content'] ##{frame_id}")
      expect(frame["loading"]).to eq("lazy")
      expect(frame.css("form")).to be_empty

      get frame["src"], headers: { "Turbo-Frame" => frame_id }

      expect(response).to have_http_status(:ok)
      content = Nokogiri::HTML5(response.body).at_css("##{frame_id}")
      expect(content.at_css("form[action='#{ledger_item_toggle_tag_path(item)}']").text).to include("Food", "✓")
      expect(content.at_css("form[action='#{event_tag_path(event, tag)}']")).to be_present
      expect(content.text).to include("Create tag")
    end
  end
end
