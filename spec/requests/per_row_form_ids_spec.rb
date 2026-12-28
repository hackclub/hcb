# frozen_string_literal: true

require "rails_helper"

# Each of these pages renders the same form once per record.
RSpec.describe "Per-row form ids", type: :request do
  let_it_be(:admin) { create(:user, :make_admin) }
  let_it_be(:event) { create(:event) }

  before do
    session = create(:user_session, user: admin, verified: true, expiration_at: 1.hour.from_now)
    allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(session)
  end

  def page
    Nokogiri::HTML(response.body)
  end

  def ids_of(name)
    page.css("[name='#{name}']").pluck("id")
  end

  it "labels each rejection template's own message" do
    application = create(:event_application, aasm_state: :under_review)

    get submission_application_path(application)

    messages = page.css("textarea[name='rejection_message']")
    expect(messages.size).to eq(application.rejection_messages.size)
    messages.each do |message|
      label = message.ancestors("form").first.css("label").sole
      expect(label["for"]).to eq(message["id"])
    end
    expect(messages.pluck("id").uniq.size).to eq(messages.size)
    expect(ids_of("rejection_reason").uniq.size).to eq(messages.size)
  end

  it "gives each Google Workspace account's alias form its own ids" do
    allow_any_instance_of(GSuiteService::Verify).to receive(:results).and_return({})
    Flipper.enable(:google_workspace, event)
    g_suite = create(:g_suite, event:, aasm_state: :verified)
    create_list(:g_suite_account, 2, g_suite:)

    get event_g_suite_overview_path(event_id: event.slug)

    expect(ids_of("address").uniq.size).to eq(2)
    expect(ids_of("g_suite_account_id").uniq.size).to eq(2)
  end

  it "gives each contractor payment's review form its own ids" do
    Flipper.enable(:payroll_2025_02_13, event)
    2.times do
      payment = Employee.create!(event:, entity: create(:user)).payments.create!(title: "Hours", amount_cents: 50_00)
      Receipt.create!(receiptable: payment, user: admin, file: fixture_file_upload("receipt.png", "image/png"))
    end

    get event_employees_path(event)

    # Each modal holds the form twice, once per layout
    expect(page.css("textarea[name='review_message']").size).to eq(4)
    expect(ids_of("review_message").compact).to be_empty
    expect(page.css("[id^='employee_payment_']").pluck("id")).to match_array(Employee::Payment.ids.map { |id| "employee_payment_#{id}" })
  end

  it "gives each unlinked legal entity's link form its own ids" do
    recipient = create(:user)
    # Only recipients with a completed tax form are listed
    create(:tax_form, :completed, legal_entity: recipient.personal_legal_entity)
    legal_entities = create_list(:legal_entity, 2, managing_event: event)
    legal_entities.each { |legal_entity| create(:payee, event:, legal_entity:, email: recipient.email, imported_at: Time.current) }

    get admin_legal_entities_path(needs_tax_link: "1")

    expect(ids_of("tax_legal_entity_id").uniq.size).to eq(2)
  end

  it "gives each transaction's category form its own ids" do
    create_list(:canonical_pending_transaction, 2)

    get pending_ledger_admin_index_path

    selects = ids_of("canonical_pending_transaction[category_slug]")
    expect(selects.size).to be >= 2
    expect(selects.uniq.size).to eq(selects.size)
    expect(ids_of("context").compact).to be_empty
  end
end
