# frozen_string_literal: true

require "rails_helper"

# My Pay is where a contractor sees the files their invoices were sent with.
RSpec.describe "Invoice files on My Pay", type: :system do
  let_it_be(:contractor) { create(:user) }
  let_it_be(:event) { create(:event) }
  let_it_be(:position) { create(:payroll_position, payee: create(:payee, event:, legal_entity: contractor.personal_legal_entity), aasm_state: :onboarded) }

  def invoice_with(name, *filenames)
    position.invoices.create!(name:, amount_cents: 50_00, start_date: position.start_date, end_date: position.start_date).tap do |invoice|
      filenames.each do |filename|
        Receipt.create!(receiptable: invoice, user: contractor, upload_method: :contractor_invoice,
                        file: { io: file_fixture("receipt.png").open, filename: })
      end
    end
  end

  # Whether a click on the element reaches it, rather than something on top of it.
  # Waits, as a row that has just grown isn't hit-tested at its new size until the next frame.
  def takes_clicks?(element)
    page.document.synchronize do
      hit = element.evaluate_script(<<~JS)
        (() => {
          const box = this.getBoundingClientRect()
          const hit = document.elementFromPoint(box.left + box.width / 2, box.top + box.height / 2)
          return this.contains(hit)
        })()
      JS
      raise Capybara::ElementNotFound, "something else is at the element's click point" unless hit
    end
    true
  rescue Capybara::ElementNotFound
    false
  end

  before do
    allow(User).to receive(:system_user).and_return(create(:user, email: User::SYSTEM_USER_EMAIL))
    allow_any_instance_of(Event).to receive(:balance_available_v2_cents).and_return(1_000_00)
  end

  it "lists the files of an invoice awaiting review" do
    invoice_with("December hours", "invoice.png", "timesheet.png", "expenses.png")
    sign_in(contractor)
    visit my_pay_path

    find("summary", text: "View invoice (3 files)").click

    expect(all("details[open] a").map(&:text)).to eq(["invoice.png", "timesheet.png", "expenses.png"])
  end

  # The whole row opens the payment, so the files have to take their own clicks.
  it "opens a paid invoice's files from the payment history, not the payment" do
    invoice_with("November hours", "invoice.png", "timesheet.png").approve(reviewed_by: create(:user))
    invoice_with("October hours", "invoice.png").approve(reviewed_by: create(:user))
    sign_in(contractor)
    visit my_pay_path

    within("tr.clickable", text: "November hours") do
      find("summary", text: "View invoice (2 files)").click
      expect(page).to have_link("timesheet.png")
      expect(takes_clicks?(find_link("timesheet.png"))).to be(true)
    end
    expect(takes_clicks?(find("tr.clickable", text: "October hours").find_link("View invoice"))).to be(true)
    expect(page).to have_current_path(my_pay_path)
  end
end
