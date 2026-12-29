# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Small duplicate ids", type: :request do
  let_it_be(:admin) { create(:user, :make_admin) }

  before do
    session = create(:user_session, user: admin, verified: true, expiration_at: 1.hour.from_now)
    allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(session)
  end

  def document
    Nokogiri::HTML(response.body)
  end

  def ids(doc = document)
    doc.css("[id]").pluck("id").tally
  end

  it "sends the config's id once from the organization details form" do
    event = create(:event)
    event.config

    get edit_event_path(event, tab: "details")

    config_ids = document.css("input[name='event[config_attributes][id]']")
    expect(config_ids.pluck("value")).to eq([event.config.id.to_s])
    expect(ids["event_config_attributes_id"]).to eq(1)
  end

  def event_with_payee
    event = create(:event, :with_positive_balance)
    Flipper.enable(:payments_contractors_refresh_2026_06_26, event)
    [event, create(:payee, event:)]
  end

  it "doesn't repeat the destination field's id once the recipient list loads" do
    event, = event_with_payee

    get new_event_payment_path(event_id: event.slug)
    page = document
    get page.at_css("turbo-frame#payee_results")["src"]
    frame = document

    fields = page.css("input[name=destination]") + frame.css("input[name=destination]")
    expect(fields.pluck("value")).to eq(["payments", "payments"])
    expect(fields.pluck("id").compact).to be_empty
  end

  it "keeps the destination when editing a recipient, without an id" do
    event, payee = event_with_payee

    get new_event_payment_path(event_id: event.slug, payee_id: payee.hashid, edit_payee: true)

    field = document.css("input[name=destination]").sole
    expect(field["value"]).to eq("payments")
    expect(field["id"]).to be_nil
  end

  it "doesn't give each comment's add-reaction icon the same id" do
    report = create(:reimbursement_report, event: create(:event))
    create_list(:comment, 2, commentable: report, user: admin)

    get reimbursement_report_path(report)

    expect(document.css(".reactions-btn svg").size).to be >= 2
    expect(ids).not_to include("Layer_1")
  end
end
