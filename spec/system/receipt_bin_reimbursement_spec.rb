# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Getting reimbursed for a Receipt Bin receipt", type: :system do
  it "loads the form when the modal opens and starts a report with the receipt" do
    user = create(:user)
    event = create(:event, organizers: [user])
    receipt = ReceiptService::Create.new(uploader: user, attachments: [Rack::Test::UploadedFile.new(Rails.root.join("spec/fixtures/files/receipt.png"), "image/png")], upload_method: "receipt_center").run!.first

    sign_in(user)
    visit my_inbox_path
    find("[data-modal='create_#{receipt.id}']", visible: :all).click

    within "#create_#{receipt.id}" do
      fill_in "Report name", with: "Chicago Trip"
      fill_in "Amount", with: "12.34"
      click_on "Start report"
    end

    expect(page).to have_no_css("#create_#{receipt.id}")
    report = Reimbursement::Report.sole
    expect(page).to have_current_path(reimbursement_report_path(report))
    expect(report).to have_attributes(event:, user:, name: "Chicago Trip")
    expect(receipt.reload.receiptable).to eq(report.expenses.sole)
    expect(report.expenses.sole.amount_cents).to eq(1234)
  end
end
