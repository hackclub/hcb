# frozen_string_literal: true

require "rails_helper"

RSpec.describe Maintenance::ImportPaymentRecipientPayeesTask, type: :model do
  let(:event) { create(:event, :with_positive_balance) }

  def run_task
    task = described_class.new
    task.collection.each { |record| task.process(record) }
  end

  def ach_recipient(email: "orpheus@hackclub.com", account_number: "123456789", on: event, **attrs)
    create(:payment_recipient, event: on, email:, payment_model: "AchTransfer", name: "Orpheus",
                               routing_number: "021000021", account_number:, bank_name: "Chase", **attrs)
  end

  # Sending a transfer through a recipient overwrites the recipient's saved
  # details with the transfer's, as the old transfer form does.
  def ach_to(recipient, account_number: recipient.account_number, routing_number: "021000021", aasm_state: "deposited")
    create(:ach_transfer, event: recipient.event, payment_recipient: recipient, recipient_email: recipient.email,
                          recipient_name: recipient.name || "Orpheus", account_number:, routing_number:,
                          bank_name: "Chase", aasm_state:)
  end

  def paid_ach(email: "orpheus@hackclub.com", account_number: "123456789", **attrs)
    ach_recipient(email:, account_number:, **attrs).tap { |recipient| ach_to(recipient) }
  end

  def paid_by_payroll(payout)
    worker = Employee.create!(event:, entity: create(:user))
    worker.payments.create!(title: "Invoice", amount_cents: 100, reviewed_by: create(:user), aasm_state: "paid", payout:)
  end

  def check_recipient
    create(:payment_recipient, event:, email: "orpheus@hackclub.com", name: "Orpheus", payment_model: "IncreaseCheck",
                               address_line1: "8605 Santa Monica Blvd", address_city: "West Hollywood",
                               address_state: "CA", address_zip: "90069")
  end

  def check_to(recipient, address_line1:, **attrs)
    IncreaseCheck.insert!({ event_id: event.id, ledger_id: event.ledger.id, payment_recipient_id: recipient.id, aasm_state: "approved",
                            recipient_email: recipient.email,
                            address_line1:, address_city: "West Hollywood", address_state: "CA", address_zip: "90069",
                            created_at: Time.current, updated_at: Time.current, **attrs
})
  end

  # Validating a wire asks Column which country the bank is in.
  def stub_column_institution(country_code:)
    stub_request(:get, /api\.column\.com/).to_return(
      status: 200, body: { country_code: }.to_json, headers: { "Content-Type" => "application/json" }
    )
  end

  def paid_wire(**attrs)
    recipient = create(:payment_recipient, event:, email: "orpheus@hackclub.com", payment_model: "Wire", name: "Orpheus")
    create(:wire, :approved, event:, user: create(:user, :make_admin), payment_recipient: recipient,
                             recipient_email: recipient.email, recipient_name: "Orpheus", amount_cents: 100,
                             account_number: "GB29NWBK60161331926819", bic_code: "BARCGB22",
                             address_line1: "1 Hack Lane", address_city: "London", address_state: "London",
                             address_postal_code: "SW1A 1AA", recipient_country: :GB, **attrs)
  end

  def legal_entity
    event.payees.sole.legal_entity
  end

  it "runs from /maintenance_tasks, which can't iterate an ordered relation" do
    paid_ach

    MaintenanceTasks::Runner.run(name: described_class.name)
    perform_enqueued_jobs(only: MaintenanceTasks::TaskJob)

    expect(MaintenanceTasks::Run.last).to be_succeeded
    expect(event.payees.sole).to be_imported
  end

  it "collapses every recipient sharing an email into one imported payee" do
    paid_ach(account_number: "111111111")
    paid_ach(account_number: "222222222")

    run_task

    payee = event.payees.sole
    expect(payee).to be_imported
    expect(payee.email).to eq("orpheus@hackclub.com")
    expect(payee.legal_entity.managing_event).to eq(event)
    expect(payee.legal_entity.payout_methods.count).to eq(2)
  end

  it "keeps the same email in two events apart, since a managed entity belongs to one" do
    other_event = create(:event, :with_positive_balance)
    paid_ach
    ach_to(ach_recipient(on: other_event))

    run_task

    expect(event.payees.sole.legal_entity).not_to eq(other_event.payees.sole.legal_entity)
  end

  it "imports the details money went out on, not ones a later bounced transfer saved over them" do
    recipient = paid_ach(account_number: "111111111")
    travel_to(1.day.from_now) { ach_to(recipient, account_number: "222222222", aasm_state: "failed") }
    expect(recipient.reload.account_number).to eq("222222222")

    run_task

    expect(legal_entity.payout_methods.sole.details.account_number).to eq("111111111")
    expect(legal_entity.payout_methods.sole).to be_default
  end

  it "leaves behind a transfer sent before its recipient was edited to someone else's email" do
    recipient = ach_recipient(email: "bob@hackclub.com", account_number: "111111111", name: "Bob")
    bobs = ach_to(recipient)
    travel_to(1.day.from_now) do
      recipient.update!(email: "carol@hackclub.com", name: "Carol", account_number: "222222222")
      ach_to(recipient)
    end

    logged = []
    allow(Rails.logger).to receive(:warn) { |message| logged << message }
    expect(Rails.error).not_to receive(:report)

    run_task

    payee = event.payees.sole
    expect(payee.email).to eq("carol@hackclub.com")
    expect(payee.legal_entity.payout_methods.sole.details.account_number).to eq("222222222")

    # Logged by id, without either address.
    expect(logged).to include(a_string_matching(/AchTransfer #{bobs.id} \(PaymentRecipient #{recipient.id}\) left behind: sent to a different email/))
    expect(logged.join).not_to include("@")
  end

  it "doesn't import details no money ever went out on" do
    %w[pending rejected failed].each { |aasm_state| ach_to(ach_recipient, aasm_state:) }

    expect { run_task }.not_to change(LegalEntity, :count)

    payee = event.payees.sole
    expect(payee).to be_imported
    expect(payee.legal_entity).to be_nil
  end

  it "defaults to the details money last went out on" do
    paid_ach(account_number: "111111111")
    travel_to(1.day.from_now) { paid_ach(account_number: "222222222") }
    travel_to(2.days.from_now) { ach_to(ach_recipient(account_number: "333333333"), aasm_state: "pending") }

    run_task

    expect(legal_entity.payout_methods.count).to eq(2)
    expect(legal_entity.default_payout_method.details.account_number).to eq("222222222")
  end

  it "leaves an email the payee flow already knows alone, so a re-run can't duplicate or hijack it" do
    payee = create(:payee, event:, email: "orpheus@hackclub.com", legal_entity: create(:legal_entity))
    paid_ach

    run_task
    run_task

    expect(event.payees.reload).to contain_exactly(payee)
    expect(payee.reload.legal_entity.payout_methods).to be_empty
    expect(payee).not_to be_imported
  end

  it "creates nothing on a re-run" do
    paid_ach

    run_task

    expect { run_task }.not_to(change { [Payee.count, LegalEntity.count, LegalEntity::PayoutMethod.count] })
  end

  it "recognizes an existing payee whose email predates normalization" do
    payee = create(:payee, event:, email: "orpheus@hackclub.com")
    # Raw SQL skips normalizes, reproducing a row saved before it existed.
    Payee.where(id: payee.id).update_all("email = ' Orpheus@HackClub.com '")
    paid_ach

    run_task

    expect(event.payees.reload).to contain_exactly(payee)
  end

  it "leaves behind and logs details that can no longer make a usable payout method, without a trace of the entity" do
    recipient = ach_recipient
    transfer = ach_to(recipient)
    transfer.update_columns(routing_number_ciphertext: AchTransfer.new(routing_number: "12345").routing_number_ciphertext)

    allow(Rails.logger).to receive(:warn).and_call_original
    expect(Rails.logger).to receive(:warn).with(/AchTransfer #{transfer.id} \(PaymentRecipient #{recipient.id}\) left behind/)
    expect(Rails.error).to receive(:report).with(
      an_instance_of(described_class::PayoutMethodLeftBehind),
      hash_including(handled: true, context: hash_including(transfer_type: "AchTransfer", transfer_id: transfer.id))
    )

    expect { run_task }.not_to(change { [LegalEntity.count, PaperTrail::Version.where(item_type: "LegalEntity").count] })

    payee = event.payees.sole
    expect(payee).to be_imported
    expect(payee.legal_entity).to be_nil
    expect(payee.display_name).to eq("Orpheus")
  end

  it "skips a recipient with no email, since a payee cannot exist without one" do
    # The column is nullable and the format validation came later, so a legacy
    # row can carry no email at all. Saved unvalidated to reproduce one.
    recipient = build(:payment_recipient, event:, email: nil, payment_model: "AchTransfer", name: "Orpheus",
                                          routing_number: "021000021", account_number: "123456789", bank_name: "Chase")
    recipient.save!(validate: false)

    expect { run_task }.not_to change(Payee, :count)
  end

  it "copies a paid check's address across as a check payout method" do
    check_to(check_recipient, address_line1: "8605 Santa Monica Blvd")

    run_task

    details = legal_entity.default_payout_method.details
    expect(details).to be_a(LegalEntity::PayoutMethod::Check)
    expect(details.address_line1).to eq("8605 Santa Monica Blvd")
    expect(details.address_postal_code).to eq("90069")
  end

  it "doesn't count a stopped check as money that went out" do
    recipient = check_recipient
    check_to(recipient, address_line1: "1 Stopped St", column_status: "stopped", created_at: 1.day.from_now)
    check_to(recipient, address_line1: "2 Cashed St")

    run_task

    expect(legal_entity.payout_methods.sole.details.address_line1).to eq("2 Cashed St")
  end

  it "doesn't count a returned or undelivered check as money that went out, even the newest" do
    recipient = check_recipient
    check_to(recipient, address_line1: "1 Returned St", column_status: "second_return", created_at: 3.days.from_now)
    check_to(recipient, address_line1: "2 Bounced St", column_status: "user_initiated_returned", created_at: 2.days.from_now)
    check_to(recipient, address_line1: "3 Unknown St", column_status: "issued", column_delivery_status: "returned_to_sender", created_at: 1.day.from_now)
    check_to(recipient, address_line1: "4 Cashed St", column_status: "settled")
    check_to(recipient, address_line1: "5 Increase St", increase_status: "deposited", created_at: 1.day.ago)

    run_task

    expect(legal_entity.payout_methods.map { |method| method.details.address_line1 }).to contain_exactly("4 Cashed St", "5 Increase St")
    expect(legal_entity.default_payout_method.details.address_line1).to eq("4 Cashed St")
  end

  it "doesn't count a check whose delivery failed as money that went out" do
    recipient = check_recipient
    check_to(recipient, address_line1: "1 Undelivered St", column_status: "issued", column_delivery_status: "failed", created_at: 1.day.from_now)
    check_to(recipient, address_line1: "2 Cashed St")

    run_task

    expect(legal_entity.payout_methods.sole.details.address_line1).to eq("2 Cashed St")
  end

  it "doesn't count a reversed ACH transfer as money that went out, even as the newest" do
    recipient = paid_ach(account_number: "111111111")
    travel_to(1.day.from_now) do
      ach_to(recipient, account_number: "222222222").update!(reversal_column_id: "acht_reversal")
    end

    run_task

    expect(legal_entity.payout_methods.sole.details.account_number).to eq("111111111")
    expect(legal_entity.payout_methods.sole).to be_default
  end

  it "copies a paid wire's details across as a wire payout method, without that one payment's purpose" do
    stub_column_institution(country_code: "GB")
    paid_wire(recipient_information: { "purpose_code" => "SRV", "remittance_info" => "Invoice 12", "phone" => "1234567890" })

    run_task

    details = legal_entity.default_payout_method.details
    expect(details).to be_a(LegalEntity::PayoutMethod::Wire)
    expect(details.recipient_country).to eq("GB")
    expect(details.bic_code).to eq("BARCGB22")
    expect(details.recipient_information).to eq("phone" => "1234567890")
  end

  it "keeps each wire account's own holder name when one email was paid under several" do
    stub_column_institution(country_code: "GB")
    paid_wire(recipient_name: "Orpheus Ltd", account_number: "GB94BARC10201530093459", created_at: 2.days.ago)
    paid_wire(recipient_name: "Orpheus")

    run_task

    names = legal_entity.payout_methods.map { |method| [method.details.account_number, method.details.recipient_name] }
    expect(names).to contain_exactly(["GB29NWBK60161331926819", "Orpheus"], ["GB94BARC10201530093459", "Orpheus Ltd"])
  end

  it "imports one account paid under two spellings of a name once, under the newest" do
    stub_column_institution(country_code: "GB")
    paid_wire(recipient_name: "Orpheus H.", created_at: 2.days.ago)
    paid_wire(recipient_name: "Orpheus")

    run_task

    expect(legal_entity.payout_methods.sole.details.recipient_name).to eq("Orpheus")
  end

  it "leaves behind a wire whose details no longer make a valid method" do
    stub_column_institution(country_code: "GB")
    # SWIFT only carries the English alphabet, a rule added after this wire went out.
    paid_wire.update_columns(address_line1: "1 Hack Lañe")

    expect { run_task }.not_to change(LegalEntity, :count)
    expect(event.payees.sole.legal_entity).to be_nil
  end

  it "collapses transfers that repeat the same details into one payout method" do
    recipient = paid_ach
    2.times { ach_to(recipient) }
    paid_ach

    run_task

    expect(legal_entity.payout_methods.count).to eq(1)
  end

  it "names the payee from the most recently updated recipient that has a name" do
    # A reimbursement or payroll payout writes a recipient with no name, and it
    # must not bury the name someone actually typed in earlier.
    older = paid_ach(name: "Orpheus the Dinosaur")
    travel_to(1.day.from_now) { paid_ach(name: nil, account_number: "222222222") }
    # Every transfer overwrites its recipient's name, so the newest name lives
    # on the recipient updated last, not the one created last.
    travel_to(2.days.from_now) { older.update!(name: "Orpheus the Second") }

    run_task

    payee = event.payees.sole
    expect(payee.display_name).to eq("Orpheus the Second")
    expect(payee.legal_entity.name).to eq("Orpheus the Second")
  end

  it "falls back to the email when no recipient ever had a name" do
    # The legal entity's name is what gets sent to TaxBandits, so it can't be nil.
    ach_recipient(name: nil)

    run_task

    expect(event.payees.sole.display_name).to eq("orpheus@hackclub.com")
  end

  it "skips a recipient written behind a contractor payment, so an org can't take over the contractor's bank account" do
    # Renaming a payee's email leaves the recipient behind their past payments matching no payee.
    recipient = ach_recipient(email: "old-address@hackclub.com")
    create(:payment_attempt, payout: ach_to(recipient))

    expect { run_task }.not_to change(Payee, :count)
  end

  it "skips a recipient written behind a contractor payment whose attempt was since deleted" do
    recipient = ach_recipient(email: "old-address@hackclub.com")
    create(:payment_attempt, payout: ach_to(recipient)).update_columns(deleted_at: Time.current)
    expect(Payment::Attempt.count).to eq(0)

    expect { run_task }.not_to change(Payee, :count)
  end

  it "skips a recipient written behind a payroll payment" do
    recipient = ach_recipient(email: "employee@hackclub.com")
    paid_by_payroll(ach_to(recipient))

    expect { run_task }.not_to change(Payee, :count)
  end

  it "skips a recipient written behind a payroll payment sent by check" do
    recipient = check_recipient
    check_id = check_to(recipient, address_line1: "8605 Santa Monica Blvd").rows.first.first
    paid_by_payroll(IncreaseCheck.find(check_id))

    expect { run_task }.not_to change(Payee, :count)
  end

  it "leaves a transfer sent with no email behind, without logging the recipient's address" do
    recipient = ach_recipient
    ach_to(recipient).update_columns(recipient_email: nil)

    logged = []
    allow(Rails.logger).to receive(:warn) { |message| logged << message }

    run_task

    expect(event.payees.sole.legal_entity).to be_nil
    expect(logged.sole).to end_with("sent with no email")
    expect(logged.sole).not_to include("@")
  end

  it "takes a lock on the event's import before importing an email" do
    paid_ach
    statements = []
    subscription = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, payload| statements << payload[:sql] }

    run_task

    lock = statements.index { |sql| sql.include?("pg_advisory_xact_lock(#{Zlib.crc32("import_payment_recipient_payees:#{event.id}")})") }
    expect(lock).to be_present
    expect(lock).to be < statements.index { |sql| sql.start_with?('INSERT INTO "payees"') }
  ensure
    ActiveSupport::Notifications.unsubscribe(subscription)
  end

  it "skips a recipient written behind a reimbursement payout, whichever event it's on" do
    recipient = ach_recipient(email: "reimbursed@hackclub.com")
    now = Time.current
    report = create(:reimbursement_report, event:)
    Reimbursement::PayoutHolding.insert!({ reimbursement_reports_id: report.id, aasm_state: "sent", amount_cents: 100, ach_transfer_id: ach_to(recipient).id, created_at: now, updated_at: now })

    expect { run_task }.not_to change(Payee, :count)
  end

  it "still skips a recipient behind a payout HCB sent after another kind of transfer used it" do
    # Using a saved recipient for a check makes it a check recipient, which
    # mustn't hide the contractor payment's ACH behind it.
    recipient = ach_recipient
    create(:payment_attempt, payout: ach_to(recipient))
    check_to(recipient, address_line1: "8605 Santa Monica Blvd")
    recipient.update_columns(payment_model: "IncreaseCheck")

    expect { run_task }.not_to change(Payee, :count)
  end

  it "skips a recipient behind a transfer the system user made, even with nothing pointing at the transfer" do
    system_user = create(:user, id: User::SYSTEM_USER_ID)
    recipient = ach_recipient(email: "employee@hackclub.com")
    ach_to(recipient).update_columns(creator_id: system_user.id)

    expect { run_task }.not_to change(Payee, :count)
  end

  it "imports what a recipient was paid by every kind of transfer, whichever used it last" do
    recipient = paid_ach(account_number: "111111111")
    check_to(recipient, address_line1: "8605 Santa Monica Blvd", created_at: 1.day.from_now)
    recipient.update_columns(payment_model: "IncreaseCheck")

    run_task

    expect(legal_entity.payout_methods.map { |method| method.details.class }).to contain_exactly(LegalEntity::PayoutMethod::AchTransfer, LegalEntity::PayoutMethod::Check)
  end

  it "imports a recipient saved before recipients recorded a kind of transfer" do
    paid_ach(account_number: "111111111").update_columns(payment_model: nil)

    run_task

    expect(legal_entity.payout_methods.sole.details.account_number).to eq("111111111")
  end

  it "doesn't import a transfer another event sent through the recipient" do
    recipient = ach_recipient(account_number: "111111111")
    elsewhere = ach_to(ach_recipient(on: create(:event, :with_positive_balance), account_number: "999999999"))
    elsewhere.update_columns(payment_recipient_id: recipient.id)

    described_class.new.process(event)

    expect(event.payees.sole.legal_entity).to be_nil
  end

  it "skips the reimbursement clearinghouse, whose every transfer is a payout HCB sends itself" do
    # A retried reimbursement repoints its holding to the new transfer, so the
    # failed one's recipient no longer looks system-generated on its own.
    clearinghouse = create(:event, :with_positive_balance, id: EventMappingEngine::EventIds::REIMBURSEMENT_CLEARING)
    ach_to(ach_recipient(on: clearinghouse))

    expect { run_task }.not_to change(Payee, :count)
  end

  it "leaves an archived payee's email alone rather than bringing them back" do
    create(:payee, event:, email: "orpheus@hackclub.com", archived_at: Time.current)
    paid_ach

    expect { run_task }.not_to change(Payee, :count)
  end

  it "hands the default to the next method when the newest paid one can't be rebuilt" do
    paid_ach(account_number: "111111111")
    newest = travel_to(1.day.from_now) { ach_to(ach_recipient(account_number: "222222222")) }
    newest.update_columns(routing_number_ciphertext: AchTransfer.new(routing_number: "12345").routing_number_ciphertext)

    run_task

    expect(legal_entity.payout_methods.sole.details.account_number).to eq("111111111")
    expect(legal_entity.payout_methods.sole).to be_default
  end

  it "groups emails saved before they were normalized with their lowercase twins" do
    paid_ach(account_number: "111111111")
    legacy = paid_ach(account_number: "222222222")
    PaymentRecipient.unscoped.where(id: legacy.id).update_all(email: " Orpheus@HackClub.com ")

    run_task

    expect(legal_entity.payout_methods.count).to eq(2)
  end

  it "leaves behind a transfer whose details can't be decrypted, and imports the rest" do
    recipient = ach_recipient(account_number: "111111111")
    unreadable = ach_to(recipient)
    unreadable.update_columns(account_number_ciphertext: "not a ciphertext")
    travel_to(1.day.ago) { ach_to(recipient, account_number: "222222222") }

    expect(Rails.error).to receive(:report).with(
      having_attributes(class: described_class::PayoutMethodLeftBehind, message: "Lockbox::DecryptionError"),
      hash_including(context: hash_including(transfer_id: unreadable.id))
    )

    run_task

    expect(legal_entity.payout_methods.sole.details.account_number).to eq("222222222")
  end

  it "leaves behind a wire with a legal type Column doesn't support" do
    stub_column_institution(country_code: "GB")
    wire = paid_wire
    wire.update_columns(recipient_information: { "legal_type" => "alien" })

    run_task

    expect(event.payees.sole.legal_entity).to be_nil
  end

  it "leaves behind a wire whose recipient_information isn't a hash" do
    stub_column_institution(country_code: "GB")
    wire = paid_wire
    wire.update_columns(recipient_information: "oops")

    expect(Rails.error).to receive(:report).with(an_instance_of(described_class::PayoutMethodLeftBehind), anything)

    expect { run_task }.not_to change(LegalEntity, :count)
    expect(event.payees.sole.legal_entity).to be_nil
  end

  it "stops on a bug rather than reporting it as a record left behind" do
    paid_ach
    allow_any_instance_of(LegalEntity::PayoutMethodService::Update).to receive(:run).and_raise(NoMethodError)

    expect { run_task }.to raise_error(NoMethodError)
  end

  it "keeps the payee when a payout method hits a database error" do
    paid_ach
    allow_any_instance_of(LegalEntity::PayoutMethodService::Update).to receive(:run) do
      ActiveRecord::Base.connection.execute("SELECT 1/0")
    end

    expect(Rails.error).to receive(:report).with(
      having_attributes(class: described_class::PayoutMethodLeftBehind, message: "ActiveRecord::StatementInvalid"),
      hash_including(handled: true)
    )

    expect { run_task }.not_to change(LegalEntity, :count)

    expect(event.payees.sole.legal_entity).to be_nil
  end

  it "logs and reports a database error by its class alone, since its message can quote the row" do
    recipient = check_recipient
    check_to(recipient, address_line1: "8605 Santa Monica Blvd")
    # Postgres answers a NOT NULL violation with "Failing row contains (...)".
    ActiveRecord::Base.connection.execute("ALTER TABLE user_payout_method_checks ADD COLUMN required_by_this_spec text NOT NULL")
    LegalEntity::PayoutMethod::Check.reset_column_information

    logged = []
    reported = []
    allow(Rails.logger).to receive(:warn) { |message| logged << message }
    allow(Rails.error).to receive(:report) { |error, **| reported << error }

    run_task

    expect(reported.sole).to have_attributes(class: described_class::PayoutMethodLeftBehind, message: "ActiveRecord::NotNullViolation")
    expect(logged.sole).to end_with("left behind: ActiveRecord::NotNullViolation")
    expect(event.payees.sole.legal_entity).to be_nil
  ensure
    LegalEntity::PayoutMethod::Check.reset_column_information
  end

  it "looks for the payee again under the event's lock, so two runs can't both import an email" do
    paid_ach
    task = described_class.new

    # What another run does between this run's first look and its import.
    allow(task).to receive(:lock_import_of).and_wrap_original do |original, locked_event|
      original.call(locked_event)
      create(:payee, event:, email: "orpheus@hackclub.com", legal_entity: nil)
    end

    expect { task.process(event) }.not_to change(LegalEntity, :count)

    expect(event.payees.sole).not_to be_imported
  end

  describe "linking to the recipient's own legal entity" do
    let!(:user) { create(:user, email: "orpheus@hackclub.com", full_name: "Orpheus Dinosaur") }
    # The Tax1099 backfill's form: what a link shares, and so what puts an
    # unlinked entity in the admin queue.
    let!(:backfilled_form) { create(:tax_form, :completed, legal_entity: user.personal_legal_entity) }

    it "leaves an unlinked entity out of the admin queue when the recipient has no completed tax form" do
      backfilled_form.destroy!
      paid_ach(name: "Acme LLC")

      run_task

      expect(legal_entity.tax_legal_entity).to be_nil
      expect(LegalEntity.needs_tax_link).to be_empty
    end

    it "links to the recipient's only legal entity when the names match, even before a tax form" do
      paid_ach(name: "orpheus  dinosaur.")

      run_task

      expect(legal_entity.tax_legal_entity).to eq(user.personal_legal_entity)
      expect(legal_entity.entity_type).to eq("person")
      expect(LegalEntity.needs_tax_link).to be_empty
    end

    it "takes on a backfilled business's type and TIN" do
      user.personal_legal_entity.archive!
      business = create(:legal_entity, :business, name: "Acme LLC", users: [user], tin_hash: "acme-tin")
      paid_ach(name: "Acme LLC")

      run_task

      expect(legal_entity).to have_attributes(tax_legal_entity: business, entity_type: "business", tin_hash: "acme-tin")
    end

    it "leaves a business paid under a name that isn't the person's for an admin" do
      paid_ach(name: "Acme LLC")

      run_task

      expect(legal_entity.tax_legal_entity).to be_nil
      expect(LegalEntity.needs_tax_link).to contain_exactly(legal_entity)
    end

    %w[pending rejected failed].each do |state|
      it "doesn't let a later #{state} transfer under the person's name link a business paid under another" do
        recipient = paid_ach(name: "Acme Plumbing LLC", account_number: "111111111")
        travel_to(1.day.from_now) do
          recipient.update!(name: "Orpheus Dinosaur", account_number: "222222222")
          ach_to(recipient, aasm_state: state)
        end

        run_task

        expect(legal_entity.tax_legal_entity).to be_nil
        expect(LegalEntity.needs_tax_link).to contain_exactly(legal_entity)
      end

      it "doesn't let a later #{state} transfer to a new recipient under the person's name link a business paid under another" do
        paid_ach(name: "Acme Plumbing LLC", account_number: "111111111")
        travel_to(1.day.from_now) do
          ach_to(ach_recipient(name: "Orpheus Dinosaur", account_number: "222222222"), aasm_state: state)
        end

        run_task

        expect(legal_entity.tax_legal_entity).to be_nil
        expect(LegalEntity.needs_tax_link).to contain_exactly(legal_entity)
      end
    end

    it "counts a transfer of another kind sent through the same recipient under another name" do
      recipient = paid_ach(name: "Acme Plumbing LLC")
      check_to(recipient, address_line1: "8605 Santa Monica Blvd", recipient_name: "Orpheus Dinosaur", created_at: 1.day.from_now)
      recipient.update_columns(payment_model: "IncreaseCheck", name: "Orpheus Dinosaur")

      run_task

      expect(legal_entity.payout_methods.count).to eq(2)
      expect(legal_entity.tax_legal_entity).to be_nil
    end

    it "counts a transfer sent to the email through a recipient that has since been given another email" do
      business = paid_ach(name: "Acme Plumbing LLC", account_number: "111111111")
      paid_ach(name: "Orpheus Dinosaur", account_number: "222222222")
      travel_to(1.day.from_now) do
        business.update!(email: "bob@hackclub.com", name: "Bob")
        create(:ach_transfer, event:, payment_recipient: business, recipient_email: "bob@hackclub.com", recipient_name: "Bob",
                              account_number: "333333333", routing_number: "021000021", bank_name: "Chase", aasm_state: "pending")
      end

      run_task

      orpheus = event.payees.find_by!(email: "orpheus@hackclub.com").legal_entity
      expect(orpheus.payout_methods.sole.details.account_number).to eq("222222222")
      expect(orpheus.tax_legal_entity).to be_nil
    end

    it "counts a transfer sent to the email with no saved recipient" do
      paid_ach(name: "Orpheus Dinosaur", account_number: "111111111")
      unsaved = ach_to(ach_recipient(name: "Acme Plumbing LLC", account_number: "222222222"))
      PaymentRecipient.unscoped.where(id: unsaved.payment_recipient_id).delete_all
      unsaved.update_columns(payment_recipient_id: nil)

      run_task

      expect(legal_entity.payout_methods.sole.details.account_number).to eq("111111111")
      expect(legal_entity.tax_legal_entity).to be_nil
    end

    it "logs why an account couldn't be created without the address" do
      # The validation's message suggests the corrected address.
      paid_ach(email: "jane.doe@gmial.com", name: "Jane Doe")

      logged = []
      allow(Rails.logger).to receive(:info) { |message| logged << message }

      run_task

      expect(event.payees.sole.legal_entity.payout_methods.count).to eq(1)
      expect(logged.grep(/left for an admin to link/).sole).to end_with("User is invalid (email)")
    end

    it "leaves a recipient paid under more than one name for an admin, even when the latest matches" do
      paid_ach(name: "Acme Plumbing LLC", account_number: "111111111")
      travel_to(1.day.from_now) { paid_ach(name: "Orpheus Dinosaur", account_number: "222222222") }

      run_task

      expect(legal_entity.payout_methods.count).to eq(2)
      expect(legal_entity.tax_legal_entity).to be_nil
      expect(LegalEntity.needs_tax_link).to contain_exactly(legal_entity)
    end

    it "leaves a recipient with more than one legal entity for an admin, even when one name matches" do
      create(:legal_entity, :business, name: "Acme LLC", users: [user])
      paid_ach(name: "Orpheus Dinosaur")

      run_task

      expect(legal_entity.tax_legal_entity).to be_nil
      expect(LegalEntity.needs_tax_link).to contain_exactly(legal_entity)
    end

    it "doesn't count a banned legal entity as a candidate" do
      create(:legal_entity, :business, name: "Acme LLC", users: [user], banned_reason: "fraud")
      paid_ach(name: "Orpheus Dinosaur")

      run_task

      expect(legal_entity.tax_legal_entity).to eq(user.personal_legal_entity)
    end

    it "leaves a recipient whose only legal entity is banned for an admin" do
      user.personal_legal_entity.update!(banned_reason: "fraud")
      paid_ach(name: "Orpheus Dinosaur")

      run_task

      expect(legal_entity.tax_legal_entity).to be_nil
    end

    it "keeps the payee and its payout methods when the link is refused" do
      allow_any_instance_of(LegalEntity).to receive(:link_tax_legal_entity!) do |le|
        le.errors.add(:base, "nope")
        raise ActiveRecord::RecordInvalid, le
      end
      paid_ach(name: "Orpheus Dinosaur")

      run_task

      expect(legal_entity.payout_methods.count).to eq(1)
      expect(legal_entity.tax_legal_entity).to be_nil
      expect(LegalEntity.needs_tax_link).to contain_exactly(legal_entity)
    end

    it "doesn't create a user for a payee left without a legal entity" do
      user.destroy!
      ach_to(ach_recipient, aasm_state: "failed")

      expect { run_task }.not_to change(User, :count)
    end
  end

  describe "a recipient with no HCB account" do
    it "creates their account and leaves the managed entity unlinked, and out of the admin queue, since there's no name to confirm" do
      paid_ach

      expect { run_task }.to change(User, :count).by(1)

      user = User.find_by!(email: "orpheus@hackclub.com")
      expect(user.personal_legal_entity).to be_present
      expect(legal_entity.tax_legal_entity).to be_nil
      expect(LegalEntity.needs_tax_link).to be_empty
    end

    it "keeps the payee when the account can't be created" do
      allow(User).to receive(:find_or_create_by!).and_raise(ActiveRecord::RecordInvalid.new(User.new))
      paid_ach

      run_task

      expect(legal_entity.payout_methods.count).to eq(1)
      expect(legal_entity.tax_legal_entity).to be_nil
    end
  end
end
