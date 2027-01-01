# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Grants category", type: :request do
  let_it_be(:user) { create(:user) }
  let_it_be(:with_grants) { create(:event, plan_type: Event::Plan::HackClubAffiliate, organizers: [user]) }
  let_it_be(:without_grants) { create(:event, plan_type: Event::Plan::Standard, organizers: [user]) }

  before do
    allow_any_instance_of(SessionsHelper)
      .to receive(:find_current_session)
      .and_return(create(:user_session, user:, expiration_at: 1.hour.from_now))
  end

  def options(name)
    Nokogiri::HTML(response.body).css("select[name='#{name}'] option").pluck("value")
  end

  it "is a payment category on the transfer form unless the sending organization has no card grants" do
    get new_disbursement_path(source_event_id: with_grants.slug)
    expect(options("disbursement[payment_category_slug]")).to include("travel", "grants")

    get new_disbursement_path(source_event_id: without_grants.slug)
    expect(options("disbursement[payment_category_slug]")).to include("travel").and(satisfy { |slugs| slugs.exclude?("grants") })

    # The sender is still to be chosen, and the server checks it then.
    get new_disbursement_path
    expect(options("disbursement[payment_category_slug]")).to include("grants")
  end

  it "is an expense category only for organizations with card grants" do
    [with_grants, without_grants].each do |event|
      report = create(:reimbursement_report, event:, user:)
      create(:reimbursement_expense, report:, transaction_category_slug: nil)

      get reimbursement_report_path(report)
      expect(options("reimbursement_expense[transaction_category_slug]")).to include("travel")
      expect(options("reimbursement_expense[transaction_category_slug]").include?("grants")).to be(event == with_grants)
    end
  end

  it "stays selected on an expense already under it" do
    report = create(:reimbursement_report, event: without_grants, user:)
    expense = create(:reimbursement_expense, report:)
    expense.update_columns(transaction_category_slug: "grants")

    get reimbursement_report_path(report)
    expect(Nokogiri::HTML(response.body).css("select[name='reimbursement_expense[transaction_category_slug]'] option[selected]").pluck("value")).to eq(["grants"])
  end
end
