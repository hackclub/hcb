# frozen_string_literal: true

require "rails_helper"

# These pages render several forms with the same hidden fields. Names have to
# repeat for the forms to submit; ids can't.
RSpec.describe "Hidden field ids", type: :request do
  let_it_be(:user) { create(:user) }
  let_it_be(:event) { create(:event, organizers: [user]) }

  before do
    allow_any_instance_of(SessionsHelper)
      .to receive(:find_current_session)
      .and_return(create(:user_session, user:, expiration_at: 1.hour.from_now))
  end

  def hidden_inputs
    Nokogiri::HTML(response.body).css("input[type='hidden']")
  end

  def repeated_hidden_ids
    ids = Nokogiri::HTML(response.body).css("[id]").pluck("id").tally
    hidden_inputs.pluck("id").compact.uniq.select { |id| ids[id] > 1 }
  end

  it "aren't repeated on a reimbursement report with expenses and reactions" do
    report = create(:reimbursement_report, user:, event:)
    create_list(:reimbursement_expense, 2, report:)
    create_list(:comment, 2, commentable: report, user:).each { |comment| comment.reactions.create!(emoji: "👍", reactor: user) }

    get reimbursement_report_path(report)

    expect(hidden_inputs.pluck("name")).to include("emoji", "receiptable_id", "comment[commentable_id]")
    expect(repeated_hidden_ids).to be_empty
  end

  it "aren't repeated on the donation settings" do
    get edit_event_path(event, tab: "donations")

    expect(hidden_inputs.pluck("name").count("event[tab]")).to eq(4)
    expect(repeated_hidden_ids).to be_empty
  end

  it "aren't repeated on an organization's reimbursements" do
    get event_reimbursements_path(event)

    expect(hidden_inputs.pluck("name").count("reimbursement_report[event_id]")).to eq(2)
    expect(repeated_hidden_ids).to be_empty
  end

  it "aren't repeated when renaming a card that has a name" do
    card = create(:stripe_card, :with_stripe_id, event:, stripe_cardholder: create(:stripe_cardholder, user:), name: "Snacks")

    get edit_stripe_card_path(card)

    expect(hidden_inputs.pluck("name")).to include("stripe_card[name]")
    expect(repeated_hidden_ids).to be_empty
  end
end
