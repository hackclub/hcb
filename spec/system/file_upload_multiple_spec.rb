# frozen_string_literal: true

require "rails_helper"

# The upload field on the transfer forms (file_upload_controller.js) takes
# several files. Driven here through a contractor's invoice.
RSpec.describe "Picking several files in an upload field", type: :system do
  let_it_be(:manager) { create(:user) }
  let_it_be(:event) { create(:event) }
  let_it_be(:position) do
    create(:payroll_position, payee: create(:payee, event:), aasm_state: :onboarded,
                              start_date: Date.current - 1.month, end_date: Date.current + 1.month)
  end

  # What a file picker, a drop and a paste all do: replace the input's files,
  # then fire `change`. No names is a canceled picker, which empties the input.
  def pick(*names)
    execute_script(<<~JS, names)
      const picked = new DataTransfer()
      arguments[0].forEach(name => picked.items.add(new File([name], name, { type: 'application/pdf', lastModified: 1 })))
      const input = document.querySelector('dialog[open] input[type=file]')
      input.files = picked.files
      input.dispatchEvent(new Event('change'))
    JS
  end

  def listed_files
    all("dialog[open] .file-upload__name").map(&:text)
  end

  def files_in_input
    evaluate_script("[...document.querySelector('dialog[open] input[type=file]').files].map(file => file.name)")
  end

  def remove(name)
    find("dialog[open] button[aria-label='Remove #{name}']").click
  end

  before do
    # Flipper's instance is thread-local, so enabling it here wouldn't reach the app server
    allow(Flipper).to receive(:enabled?).and_call_original
    allow(Flipper).to receive(:enabled?).with(:payments_contractors_refresh_2026_06_26, event).and_return(true)
    allow(Flipper).to receive(:enabled?).with(:contractors_2026_12_29, event).and_return(true)
    allow(User).to receive(:system_user).and_return(create(:user, email: User::SYSTEM_USER_EMAIL))
    allow_any_instance_of(Event).to receive(:balance_available_v2_cents).and_return(1_000_00)
    create(:organizer_position, user: manager, event:, role: :manager, first_time: false)
    sign_in(manager)
    visit payroll_position_path(position)
    click_on "Upload invoice"
    expect(page).to have_css("dialog[open] input[aria-label='Start date']", wait: 10)
  end

  it "keeps every file across picks and uploads the ones that are left" do
    pick "invoice.pdf", "timesheet.pdf"
    expect(listed_files).to eq(["invoice.pdf", "timesheet.pdf"])
    expect(page).to have_button("Add another file")

    pick "expenses.pdf" # a second pick adds to the first
    pick # a canceled picker takes nothing away
    pick "invoice.pdf" # already there
    expect(listed_files).to eq(["invoice.pdf", "timesheet.pdf", "expenses.pdf"])
    expect(files_in_input).to eq(["invoice.pdf", "timesheet.pdf", "expenses.pdf"])

    remove "timesheet.pdf"
    expect(listed_files).to eq(["invoice.pdf", "expenses.pdf"])

    find("input[aria-label='Start date']").fill_in(with: Date.current.iso8601)
    find("input[aria-label='End date']").fill_in(with: Date.current.iso8601)
    page.driver.browser.keyboard.type(:Escape) # the calendar
    expect(page).to have_css("input[aria-label='Start date'][aria-expanded='false']")
    fill_in "Description", with: "Engineering hours"
    fill_in "Amount", with: "50"
    click_on "Upload & approve invoice"

    expect(page).to have_no_css("dialog[open]", wait: 10)
    receipts = Payroll::Invoice.sole.receipts.order(:id)
    expect(receipts.map { |receipt| receipt.file.filename.to_s }).to eq(["invoice.pdf", "expenses.pdf"])
  end

  it "goes back to the empty field once every file is removed" do
    pick "invoice.pdf"
    remove "invoice.pdf"

    expect(listed_files).to be_empty
    expect(files_in_input).to be_empty
    expect(page).to have_button("Attach file")
    # Still required: the form won't submit without one
    expect(evaluate_script("document.querySelector('dialog[open] input[type=file]').validity.valueMissing")).to be(true)
  end

  it "leaves out the files over a field's limit" do
    # No form sets a limit yet
    execute_script("document.querySelector('dialog[open] [data-controller~=file-upload]').dataset.fileUploadMaxFilesValue = 2")

    pick "invoice.pdf", "timesheet.pdf", "expenses.pdf"
    expect(listed_files).to eq(["invoice.pdf", "timesheet.pdf"])
    expect(files_in_input).to eq(["invoice.pdf", "timesheet.pdf"])
    expect(page).to have_css("dialog[open] [role=status]", text: "You can attach up to 2 files, so 1 wasn't added.")
    expect(page).to have_button("Up to 2 files", disabled: true)

    remove "timesheet.pdf"
    expect(page).to have_button("Add another file")
    expect(page).to have_no_css("dialog[open] [role=status]", text: "wasn't added")
  end
end
