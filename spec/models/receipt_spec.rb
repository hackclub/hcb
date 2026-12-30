# frozen_string_literal: true

require "rails_helper"

RSpec.describe Receipt, type: :model do
  before { allow(CloudflareBrowserRun).to receive(:pdf).and_return("%PDF-1.4") }

  def build_receipt(receiptable:, **attributes)
    described_class.new(receiptable:, upload_method: :api, **attributes).tap do |receipt|
      receipt.file.attach(
        io: StringIO.new(File.binread(Rails.root.join("spec/fixtures/files/receipt.png"))),
        filename: "receipt.png",
        content_type: "image/png"
      )
    end
  end

  it "rejects an ordinary PDF upload claiming to be a lost receipt statement" do
    charge = create(:canonical_pending_transaction).local_hcb_code
    charge.no_or_lost_receipt!
    file = Rack::Test::UploadedFile.new(StringIO.new("%PDF-1.4"), "application/pdf", original_filename: "receipt.pdf")

    expect {
      ReceiptService::Create.new(receiptable: charge, uploader: create(:user), attachments: [file], upload_method: "lost_receipt_statement").run!
    }.to raise_error(ActiveRecord::RecordInvalid, /Lost receipt statement/)

    expect(charge.receipts).to be_empty
    expect(charge.reload).to be_no_or_lost_receipt
    expect(charge.ledger_item.reload).to be_no_or_lost_receipt

    file.rewind
    receipt = described_class.create!(receiptable: charge, user: create(:user), file:, upload_method: :api)
    expect(receipt.update(upload_method: :lost_receipt_statement)).to eq(false)
    expect(receipt.reload).to be_api
  end

  it "keeps the lost receipt marker while the statement is on file" do
    transaction = create(:canonical_pending_transaction, amount_cents: -100, raw_pending_stripe_transaction: create(:raw_pending_stripe_transaction))
    create(:canonical_pending_event_mapping, canonical_pending_transaction: transaction, event: create(:event))
    charge = transaction.local_hcb_code
    statement = LostReceipt::Statement.new(date: Date.current, merchant: "Stationery Shop", purpose: "Workshop supplies",
                                           signer_name: "Alex Example", confirmed: true,
                                           items_attributes: [{ description: "Notebooks", quantity: 1, unit_amount_cents: 100 }])
    expect(statement.submit(receiptable: charge)).to eq(true)
    statement.attach_pdf!
    receipt = build_receipt(receiptable: charge.ledger_item, user: create(:user))
    receipt.save!
    expect(charge.reload).to be_no_or_lost_receipt
    expect(charge.ledger_item.reload).to be_no_or_lost_receipt
    # The statement isn't counted alongside the real receipt.
    expect(charge.ledger_item.receipt_count).to eq(1)

    statement.receipt.destroy!
    expect(charge.reload).not_to be_missing_receipt
    expect(charge).not_to be_no_or_lost_receipt
    expect(charge.ledger_item.reload).not_to be_no_or_lost_receipt
    expect(charge.receipts.count).to eq(1)

    receipt.update!(receiptable: nil)
    expect(charge.reload).to be_missing_receipt
    expect(charge.ledger_item.reload).to be_missing_receipt
  end

  it "marks the transaction missing a receipt again when its statement is moved to the receipt bin" do
    transaction = create(:canonical_pending_transaction, amount_cents: -100, raw_pending_stripe_transaction: create(:raw_pending_stripe_transaction))
    create(:canonical_pending_event_mapping, canonical_pending_transaction: transaction, event: create(:event))
    charge = transaction.local_hcb_code
    user = create(:user, full_name: "Alex Example")
    statement = LostReceipt::Statement.new(date: Date.current, merchant: "Stationery Shop", purpose: "Workshop supplies",
                                           signer_name: "Alex Example", confirmed: true, submitter: user,
                                           items_attributes: [{ description: "Notebooks", quantity: 1, unit_amount_cents: 100 }])
    expect(statement.submit(receiptable: charge)).to eq(true)
    statement.attach_pdf!
    expect(charge.ledger_item.reload).to have_attributes(receipt_count: 0, no_or_lost_receipt?: true)

    statement.receipt.update!(receiptable: nil)

    expect(charge.ledger_item.reload).to have_attributes(receipt_count: 0, marked_no_or_lost_receipt_at: nil)
    expect(charge.ledger_item).to be_missing_receipt
    expect(charge.reload).to be_missing_receipt
  end

  it "does not let a lost receipt statement resolve a different transaction" do
    charge, other = Array.new(2) { create(:canonical_pending_transaction, amount_cents: -100).local_hcb_code }
    statement = LostReceipt::Statement.new(date: Date.current, merchant: "Stationery Shop", purpose: "Workshop supplies",
                                           signer_name: "Alex Example", confirmed: true, submitter: create(:user, full_name: "Alex Example"),
                                           items_attributes: [{ description: "Notebooks", quantity: 1, unit_amount_cents: 100 }])
    statement.submit(receiptable: charge)
    statement.attach_pdf!
    receipt = statement.receipt

    expect(receipt.update(receiptable: other.ledger_item)).to eq(false)
    # Not by way of the receipt bin either.
    receipt.reload.update!(receiptable: nil)
    expect(receipt.update(receiptable: other.ledger_item)).to eq(false)
    expect(other.ledger_item.reload).not_to be_no_or_lost_receipt
  end

  describe "file size" do
    let_it_be(:receiptable) { create(:ledger_item) }

    # The size validator reads blob.byte_size, so set it instead of uploading 50 MB
    def receipt_of_size(bytes)
      build_receipt(receiptable:).tap { |receipt| receipt.file.blob.byte_size = bytes }
    end

    it "accepts a file of exactly MAX_FILE_SIZE" do
      receipt = receipt_of_size(Receipt::MAX_FILE_SIZE)
      receipt.validate
      expect(receipt.errors[:file]).to be_empty
    end

    it "rejects a file one byte over MAX_FILE_SIZE" do
      receipt = receipt_of_size(Receipt::MAX_FILE_SIZE + 1)
      receipt.validate
      expect(receipt.errors[:file]).to be_present
    end

    it "keeps the limit at 50 MB" do
      expect(Receipt::MAX_FILE_SIZE).to eq(50.megabytes)
    end
  end

  describe "file type" do
    let_it_be(:receiptable) { create(:hcb_code) }

    def receipt_with(io:, filename:, content_type:, user: nil, upload_method: :api)
      described_class.new(receiptable:, upload_method:, user:).tap do |receipt|
        receipt.file.attach(io: StringIO.new(io), filename:, content_type:)
      end
    end

    let(:csv) { "Merchant,Amount\nHack Club,12.34\n" }

    it "accepts a CSV from an auditor" do
      receipt = receipt_with(io: csv, filename: "receipt.csv", content_type: "text/csv", user: create(:user, :make_auditor))
      expect(receipt).to be_valid
    end

    it "rejects a CSV from a non-auditor" do
      receipt = receipt_with(io: csv, filename: "receipt.csv", content_type: "text/csv", user: create(:user))
      expect(receipt).not_to be_valid
      expect(receipt.errors[:file].join).to include("cannot be a CSV")
    end

    it "rejects a CSV with no uploader" do
      receipt = receipt_with(io: csv, filename: "receipt.csv", content_type: "text/csv")
      expect(receipt).not_to be_valid
    end

    it "lets a duplicated CSV through whoever uploaded it" do
      receipt = receipt_with(io: csv, filename: "receipt.csv", content_type: "text/csv", user: create(:user), upload_method: :duplicate)
      expect(receipt).to be_valid
    end

    it "accepts a CSV from an admin" do
      receipt = receipt_with(io: csv, filename: "receipt.csv", content_type: "text/csv", user: create(:user, :make_admin))
      expect(receipt).to be_valid
    end

    it "rejects a CSV from an admin who is pretending not to be one" do
      receipt = receipt_with(io: csv, filename: "receipt.csv", content_type: "text/csv", user: create(:user, :make_admin, pretend_is_not_admin: true))
      expect(receipt).not_to be_valid
    end

    it "keeps an existing CSV receipt valid once its uploader is no longer an auditor" do
      user = create(:user, :make_auditor)
      receipt = receipt_with(io: csv, filename: "receipt.csv", content_type: "text/csv", user:)
      receipt.save!
      user.update!(access_level: :user)

      expect(receipt.reload).to be_valid
    end

    it "rejects a file type that isn't an image, a PDF or a CSV" do
      receipt = receipt_with(io: "hello", filename: "receipt.txt", content_type: "text/plain", user: create(:user, :make_auditor))
      expect(receipt).not_to be_valid
    end

    it "accepts a real PNG" do
      receipt = receipt_with(io: File.binread(Rails.root.join("spec/fixtures/files/receipt.png")), filename: "receipt.png", content_type: "image/png", user: create(:user))
      expect(receipt).to be_valid
    end
  end

  describe "#preview" do
    it "renders a CSV receipt's preview once per instance" do
      receipt = described_class.new(receiptable: create(:hcb_code), upload_method: :api, user: create(:user, :make_auditor))
      receipt.file.attach(io: StringIO.new("Merchant,Amount\nHack Club,12.34\n"), filename: "receipt.csv", content_type: "text/csv")
      receipt.save!

      expect(receipt.file).to receive(:previewable?).once.and_call_original
      first = receipt.preview
      expect(receipt.preview).to eq(first)

      # CI installs libvips; locally a missing libvips just means no preview.
      expect(first).to be_present if CsvPreview.text_supported? || ENV["CI"]
    end
  end

  describe "card locking" do
    include_context "card locking charges"

    # The person who uploads a receipt is not necessarily the cardholder: an org
    # teammate may upload it, or an unauthenticated email-link upload has no user
    # at all. The unlock recompute must target the cardholder on the charge (whose
    # cards are locked), never the uploader.
    let_it_be(:uploader) { create(:user) }
    # One charge for the group; each example's receipts roll back with it.
    let_it_be(:user) { create(:user) }
    let_it_be(:event) { create(:event, plan_type: Event::Plan::Standard) }
    let_it_be(:charge) do
      # As the shared context's `before` does, but in time for this charge.
      Flipper.enable(:card_locking_enabled_on_07_17_2026, user)
      create_settled_card_charge(user:, settled_at: 3.days.ago)
    end

    # Unlock-only, so that attaching or removing a receipt can never be the thing
    # that locks someone's cards.
    it "re-evaluates card locking for the cardholder when a receipt is created" do
      expect { build_receipt(receiptable: charge, user: uploader).save! }
        .to have_enqueued_job(User::UpdateCardLockingJob).with(user:, unlock_only: true, notify_progress: true)
    end

    it "targets the cardholder even when the receipt has no user (email-link upload)" do
      expect { build_receipt(receiptable: charge, user: nil).save! }
        .to have_enqueued_job(User::UpdateCardLockingJob).with(user:, unlock_only: true, notify_progress: true)
    end

    it "re-evaluates card locking for the cardholder when a receipt is destroyed" do
      receipt = build_receipt(receiptable: charge, user: uploader)
      receipt.save!

      expect { receipt.destroy! }
        .to have_enqueued_job(User::UpdateCardLockingJob).with(user:, unlock_only: true, notify_progress: false)
    end

    it "does not enqueue anything for a receiptable that is not a card charge" do
      expect { build_receipt(receiptable: create(:hcb_code), user: uploader).save! }
        .not_to have_enqueued_job(User::UpdateCardLockingJob)
    end
  end

  describe "a receiptable's limit" do
    let(:uploader) { create(:user) }
    let(:position) { create(:payroll_position, payee: create(:payee, event: create(:event)), aasm_state: :onboarded) }
    let(:invoice) { position.invoices.create!(name: "Hours", amount_cents: 50_00, start_date: position.start_date, end_date: position.start_date) }

    def upload(receiptable)
      Receipt.new(receiptable:, user: uploader, upload_method: :contractor_invoice,
                  file: { io: file_fixture("receipt.png").open, filename: "receipt.png", content_type: "image/png" })
    end

    before { stub_const("Payroll::Invoice::MAX_FILES", 2) }

    it "refuses a receipt once the receiptable is full" do
      2.times { upload(invoice).save! }

      full = upload(invoice)
      expect(full).not_to be_valid
      expect(full.errors[:base]).to include("No more than 2 files can be attached here")
    end

    it "refuses one moved there from the Receipt Bin too" do
      2.times { upload(invoice).save! }
      in_bin = upload(nil).tap(&:save!)

      expect(in_bin.update(receiptable: invoice)).to be(false)
    end

    it "leaves receipts already on a full receiptable editable" do
      receipts = Array.new(2) { upload(invoice).tap(&:save!) }

      expect(receipts.first.update(suggested_memo: "December hours")).to be(true)
    end

    it "doesn't limit a receiptable without one" do
      payment = create(:payment)

      3.times { upload(payment).save! }
      expect(payment.receipts.count).to eq(3)
    end
  end
end
