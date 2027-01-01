# frozen_string_literal: true

require "rails_helper"

# The uploading controller finds each form's button by the id the form names
RSpec.describe "Receipt upload buttons", type: :request do
  let_it_be(:user) { create(:user) }
  let_it_be(:event) { create(:event, organizers: [user]) }

  before do
    allow_any_instance_of(SessionsHelper)
      .to receive(:find_current_session)
      .and_return(create(:user_session, user:, expiration_at: 1.hour.from_now))
  end

  it "have their own ids on a reimbursement report with several expenses" do
    report = create(:reimbursement_report, user:, event:)
    create_list(:reimbursement_expense, 2, report:)

    get reimbursement_report_path(report)

    forms = Nokogiri::HTML(response.body).css("form[data-uploading-button-value]")
    ids = forms.pluck("data-uploading-button-value")
    expect(ids.size).to eq(2)
    expect(ids.uniq.size).to eq(2)
    expect(forms.map { |form| form.at_css("label.receipt-ticket__main")["id"] }).to eq(ids)
  end
end
