# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Unique ids", type: :request do
  let_it_be(:admin) { create(:user, :make_admin) }

  before do
    session = create(:user_session, user: admin, verified: true, expiration_at: 1.hour.from_now)
    allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(session)
  end

  def ids
    Nokogiri::HTML(response.body).css("[id]").pluck("id").tally
  end

  it "doesn't repeat the approve button's id when a report is paid by Wise" do
    user = create(:user)
    user.personal_legal_entity.payout_methods.create!(details: build(:wise_transfer_payout_method_details), default: true)
    report = create(:reimbursement_report, user:, event: create(:event))
    create(:reimbursement_expense, report:)
    report.update_columns(aasm_state: "reimbursement_requested", currency: "GBP")

    get reimbursement_report_path(report)

    expect(response.body).to include("Preferred: Process as reimbursement report")
    expect(ids).not_to include("submit_button")
  end

  it "doesn't repeat the status badge's id on a pre-authorization" do
    card_grant = create(:card_grant, event: create(:event, :with_positive_balance, plan_type: Event::Plan::HackClubAffiliate))
    CardGrant::PreAuthorization.create!(card_grant:)

    get card_grant_pre_authorizations_path(card_grant)

    expect(response.body).to include("Fraud prevention information")
    expect(ids).not_to include("status_badge")
  end

  it "renders one team frame on the activation flow, around the rows" do
    event = create(:event, demo_mode: true, organizers: [create(:user)])

    get event_activation_flow_path(event_id: event.slug)

    expect(Nokogiri::HTML(response.body).css("turbo-frame#team_position").sole.css("tbody tr").size).to eq(1)
  end

  it "doesn't repeat a row id for Emburse transfers" do
    event = create(:event)
    2.times { EmburseTransfer.create!(event:, creator: admin, load_amount: 100_00) }

    get event_emburse_cards_overview_path(event)

    expect(response.body.scan("$100.00").size).to be >= 2
    expect(ids).not_to include("lcr_row")
  end

  it "keeps the active filters on My cards without giving them the tabs' ids" do
    get my_cards_path(status: "active", type: "virtual")

    filters = Nokogiri::HTML(response.body).css("input[type=hidden][name=status], input[type=hidden][name=type]")
    expect(filters.pluck("value")).to eq(["active", "virtual"])
    expect(filters.pluck("id").compact).to be_empty
  end

  it "gives each comment's reactions one element with their id" do
    report = create(:reimbursement_report, event: create(:event))
    comment = create(:comment, commentable: report, user: admin)

    get reimbursement_report_path(report)

    expect(ids["reactions_#{comment.id}"]).to eq(1)
  end
end
