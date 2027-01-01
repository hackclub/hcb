# frozen_string_literal: true

require "rails_helper"

# Reviewing a contractor's invoice: clicking its row on the contractor's page
# opens the invoice's own page, which is the only place to approve or reject it.
RSpec.describe "Contractor invoice review", type: :system do
  let_it_be(:manager) { create(:user) }
  let_it_be(:event) { create(:event) }
  let_it_be(:payee) { create(:payee, event:, display_name: "Fiona Hackworth") }
  let_it_be(:position) { create(:payroll_position, payee:, aasm_state: :onboarded) }
  let(:position_page) { payroll_position_path(position) }

  before do
    # Flipper's instance is thread-local, so enabling it here wouldn't reach the app server
    allow(Flipper).to receive(:enabled?).and_call_original
    allow(Flipper).to receive(:enabled?).with(:payments_contractors_refresh_2026_06_26, event).and_return(true)
    allow(Flipper).to receive(:enabled?).with(:contractors_2026_12_29, event).and_return(true)
    allow(User).to receive(:system_user).and_return(create(:user, email: User::SYSTEM_USER_EMAIL))
    allow_any_instance_of(Event).to receive(:balance_available_v2_cents).and_return(1_000_00)
    create(:organizer_position, user: manager, event:, role: :manager, first_time: false)
  end

  def create_invoice(name, amount_cents: 50_00, attachment: true)
    position.invoices.create!(name:, amount_cents:, currency: "USD", start_date: position.start_date, end_date: position.start_date).tap do |invoice|
      next unless attachment

      Receipt.create!(receiptable: invoice, user: create(:user), upload_method: :contractor_invoice,
                      file: { io: file_fixture("receipt.png").open, filename: "receipt.png" })
    end
  end

  # Menus slide open with jQuery; a click that lands mid-slide can miss its target
  def visit_without_animations(path)
    visit path
    page.execute_script("jQuery.fx.off = true")
    # The sidebar's badges load in their own turbo frames; wait for them so a late
    # frame render doesn't land mid-click
    expect(page).to have_no_css("turbo-frame[src]:not([loading=lazy]):not([complete])", visible: :all, wait: 10)
  end

  # Clicks the row itself (its stretched link), near its left edge
  def open_row(text)
    find("tr.clickable", text:).find("a.stretched-link").click(x: 5, y: 5)
  end

  # Opens the invoice the way a reviewer does: by clicking its row on the contractor's page
  def open_invoice(invoice)
    visit position_page
    find("tr.clickable", text: invoice.name).find("a.stretched-link").click
    expect(page).to have_current_path(payroll_invoice_path(invoice), wait: 10)
  end

  # The rendered status, since a stray test-only favicon request can swallow the flash
  def have_invoice_status(status)
    have_css("aside .badge", text: status, wait: 10)
  end

  # Approving pays the contractor, so it asks for confirmation first
  def approve_invoice
    select "Professional fees (contractors)", from: "Category"
    click_button "Approve"
    within(".swal-modal") { click_button "Confirm" }
  end

  context "as a manager" do
    before { sign_in(manager) }

    it "approves only the invoice whose row was opened" do
      other = create_invoice("Week 1 hours", amount_cents: 75_00)
      invoice = create_invoice("Week 2 hours", amount_cents: 50_00)
      visit position_page
      expect(page).to have_no_css("th", text: "Attachment")

      expect(page).to have_no_button("Approve").and have_no_button("Reject")
      expect(page).to have_css("h3 .contractor-review-badge", text: "2")

      open_invoice(invoice)
      expect(page).to have_text("receipt.png")
      expect(page).to have_text("$50.00")
      expect(page).to have_button("Reject")
      approve_invoice

      expect(page).to have_invoice_status("Approved")
      expect(page).to have_current_path(payroll_invoice_path(invoice))
      expect(page).to have_no_button("Approve")
      expect(invoice.reload).to be_approved
      expect(other.reload).to be_submitted
      expect(Payment.sole).to have_attributes(amount_cents: 50_00, transaction_category_slug: "professional-fees-contractors")

      click_link "Back to Fiona Hackworth's contract"
      expect(page).to have_css("h3 .contractor-review-badge", text: "1")
    end

    it "approves only after the confirmation" do
      invoice = create_invoice("Week 1 hours")
      open_invoice(invoice)

      select "Professional fees (contractors)", from: "Category"
      click_button "Approve"
      within(".swal-modal") do
        expect(page).to have_text("Approve and pay $50.00 to Fiona Hackworth?")
        click_button "Cancel"
      end

      expect(page).to have_no_css(".swal-modal")
      expect(invoice.reload).to be_submitted
      expect(Payment.count).to eq(0)
    end

    it "asks for a category before approving, but not before rejecting" do
      invoice = create_invoice("Week 1 hours")
      open_invoice(invoice)

      click_button "Approve"
      expect(page).to have_no_css(".swal-modal")
      expect(find_field("Category").evaluate_script("this.validity.valueMissing")).to eq(true)

      click_button "Reject"
      within(".swal-modal") { click_button "Confirm" }

      expect(page).to have_invoice_status("Rejected")
      expect(Payment.count).to eq(0)
    end

    it "leaves a comment on the invoice" do
      invoice = create_invoice("Week 1 hours")
      open_invoice(invoice)

      fill_in "comment_textarea", with: "Could you add the dates to this?"
      click_button "Add comment"

      expect(page).to have_css(".comments", text: "Could you add the dates to this?", wait: 10)
      expect(invoice.comments.sole).to have_attributes(user: manager, content: "Could you add the dates to this?")
    end

    it "rejects only after the confirmation" do
      invoice = create_invoice("Week 1 hours")
      open_invoice(invoice)

      click_button "Reject"
      within(".swal-modal") { click_button "Cancel" }
      expect(page).to have_no_css(".swal-modal")
      expect(invoice.reload).to be_submitted

      click_button "Reject"
      within(".swal-modal") { click_button "Confirm" }

      expect(page).to have_invoice_status("Rejected")
      expect(invoice.reload).to be_rejected
      expect(Payment.count).to eq(0)
    end

    it "pays nothing when the invoice was reviewed while the page was open" do
      invoice = create_invoice("Week 1 hours")
      open_invoice(invoice)
      invoice.mark_rejected!(create(:user))

      approve_invoice

      expect(page).to have_invoice_status("Rejected")
      expect(invoice.reload).to be_rejected
      expect(Payment.count).to eq(0)
    end

    it "offers no review actions on an invoice that was already reviewed" do
      invoice = create_invoice("Week 1 hours")
      invoice.mark_rejected!(manager)
      visit position_page
      expect(page).to have_no_css("h3 .contractor-review-badge")

      open_invoice(invoice)
      expect(page).to have_text("receipt.png")
      expect(page).to have_no_button("Approve", visible: :all)
      expect(page).to have_no_button("Reject", visible: :all)
    end

    it "reviews an invoice without an attachment from its page" do
      invoice = create_invoice("Week 1 hours", attachment: false)
      open_invoice(invoice)

      expect(page).to have_text("No attachment")
      approve_invoice

      expect(page).to have_invoice_status("Approved")
      expect(invoice.reload).to be_approved
    end

    it "goes back to the contractor's page" do
      invoice = create_invoice("Week 1 hours")
      open_invoice(invoice)

      click_link "Back to Fiona Hackworth's contract"

      expect(page).to have_current_path(position_page)
    end

    it "opens the invoice's page from the contractor popover on the contractors page" do
      invoice = create_invoice("Week 1 hours")
      visit_without_animations event_contractors_path(event_id: event.slug)

      open_row("Fiona Hackworth")
      # The popover fetches the contract page in its own frame
      expect(page).to have_css("#shared_popover tr.clickable", text: invoice.name, wait: 10)
      within("#shared_popover") { open_row(invoice.name) }

      # The row's link breaks out of the popover's frame to the invoice's own page
      expect(page).to have_current_path(payroll_invoice_path(invoice), wait: 10)
      approve_invoice

      expect(page).to have_invoice_status("Approved")
      expect(invoice.reload).to be_approved
    end
  end

  context "as a reader" do
    it "shows the invoice without any way to review it" do
      reader = create(:user)
      create(:organizer_position, user: reader, event:, role: :reader, first_time: false)
      invoice = create_invoice("Week 1 hours")
      sign_in(reader)

      open_invoice(invoice)

      expect(page).to have_text("receipt.png")
      expect(page).to have_no_button("Approve", visible: :all)
      expect(page).to have_no_button("Reject", visible: :all)
    end
  end

  context "as an outsider" do
    it "can't open the invoice" do
      invoice = create_invoice("Week 1 hours")
      sign_in(create(:user))

      visit payroll_invoice_path(invoice)

      expect(page).to have_no_text("receipt.png")
      expect(page).to have_no_current_path(payroll_invoice_path(invoice))
    end
  end
end
