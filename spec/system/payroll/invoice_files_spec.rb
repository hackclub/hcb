# frozen_string_literal: true

require "rails_helper"

# An invoice's files can be added to and removed until it's reviewed: by the
# organization on the invoice's page, and by the contractor from My Pay.
RSpec.describe "Files on a contractor's invoice", type: :system do
  let_it_be(:manager) { create(:user) }
  let_it_be(:contractor) { create(:user) }
  let_it_be(:event) { create(:event) }
  let_it_be(:payee) { create(:payee, event:, legal_entity: contractor.personal_legal_entity, display_name: "Fiona Hackworth") }
  let_it_be(:position) { create(:payroll_position, payee:, aasm_state: :onboarded) }
  let!(:invoice) do
    position.invoices.create!(name: "December hours", amount_cents: 50_00, start_date: position.start_date, end_date: position.start_date).tap do |invoice|
      %w[invoice.png timesheet.png].each do |filename|
        Receipt.create!(receiptable: invoice, user: contractor, upload_method: :contractor_invoice,
                        file: { io: file_fixture("receipt.png").open, filename: })
      end
    end
  end

  before do
    # Flipper's instance is thread-local, so enabling it here wouldn't reach the app server
    allow(Flipper).to receive(:enabled?).and_call_original
    allow(Flipper).to receive(:enabled?).with(:payments_contractors_refresh_2026_06_26, event).and_return(true)
    allow(Flipper).to receive(:enabled?).with(:contractors_2026_12_29, event).and_return(true)
    create(:organizer_position, user: manager, event:, role: :manager, first_time: false)
  end

  it "lets the organization remove a file, and offers to add one" do
    sign_in(manager)
    visit payroll_invoice_path(invoice)

    expect(page).to have_text("Files added here are shared with Fiona Hackworth")
    expect(page).to have_css("label", text: "Add a file")

    within(".card", text: "timesheet.png") { click_link "Remove" }
    within(".swal-modal") do
      expect(page).to have_text("Remove timesheet.png from this invoice?")
      click_button "Confirm"
    end

    expect(page).to have_no_text("timesheet.png", wait: 10)
    expect(page).to have_text("invoice.png")
    expect(invoice.receipts.map { |receipt| receipt.file.filename.to_s }).to eq(["invoice.png"])
  end

  it "leaves a reviewed invoice's files as they are" do
    invoice.mark_rejected!(manager)
    sign_in(manager)
    visit payroll_invoice_path(invoice)

    expect(page).to have_text("timesheet.png")
    expect(page).to have_no_link("Remove")
    expect(page).to have_no_css("label", text: "Add a file")
  end

  it "lets the contractor add files from My Pay" do
    sign_in(contractor)
    visit my_pay_path

    # Picking the files sends them
    attach_file "Add file", [file_fixture("receipt.png"), file_fixture("receipt.png")], make_visible: true

    Timeout.timeout(Capybara.default_max_wait_time) { sleep 0.1 until invoice.receipts.count == 4 }
    expect(page).to have_current_path(my_pay_path)
    expect(invoice.receipts.order(:id).last(2).pluck(:user_id, :upload_method)).to eq([[contractor.id, "contractor_invoice"]] * 2)
  end
end
