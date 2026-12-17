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

  # Real Tesseract and ImageMagick, no mocks.
  describe "auto rotation on upload" do
    let(:upright) { Rails.root.join("spec/fixtures/files/rotation_receipt.png").to_s }

    # quick_expense rotates as the receipt is created; most others do it in SuggestPairingsJob
    def new_receipt(io:, content_type: "image/png", filename: "receipt.png", **attributes)
      described_class.new(receiptable: create(:hcb_code), user: create(:user), upload_method: :quick_expense, **attributes).tap do |receipt|
        receipt.file.attach(io:, filename:, content_type:)
      end
    end

    def receipt_turned(degrees, **attributes)
      new_receipt(io: ImageProcessing::MiniMagick.source(upright).rotate(degrees).call, **attributes).tap(&:save!)
    end

    def rotation_needed(receipt)
      receipt.file.blob.open { |file| ReceiptService::DetectRotation.new(path: file.path).run }
    end

    [90, 180, 270].each do |degrees|
      it "turns a receipt uploaded #{degrees} degrees clockwise upright and keeps the upload" do
        receipt = perform_enqueued_jobs(only: ActiveStorage::PurgeJob) { receipt_turned(degrees) }

        # the same instance the uploader's request holds already sees the upright file
        expect(rotation_needed(receipt)).to be_nil
        expect(MiniMagick::Image.read(receipt.file.download).dimensions).to eq([542, 735])
        expect(receipt.file.filename.to_s).to eq("receipt.png")
        expect(receipt.file.content_type).to eq("image/png")
        # the purge job for the replaced attachment has run by now
        expect(receipt.original_file.blob).not_to eq(receipt.file.blob)
        expect(rotation_needed(described_class.new(file: receipt.original_file.blob))).to eq(360 - degrees)
      end
    end

    it "rotates before pairing suggestions run or are queued" do
      seen = []
      allow(ReceiptService::Suggest).to receive(:new) do |receipt:|
        seen << receipt.original_file.attached?
        instance_double(ReceiptService::Suggest, run!: nil)
      end

      ReceiptService::Create.new(
        attachments: [{ io: ImageProcessing::MiniMagick.source(upright).rotate(90).call, filename: "receipt.png", content_type: "image/png" }],
        uploader: create(:user), upload_method: :quick_expense, receiptable: create(:hcb_code)
      ).run!
      expect(seen).to eq([true])

      # other uploads rotate in the job, so the upload request doesn't wait
      receipt = nil
      expect { receipt = receipt_turned(90, upload_method: :api) }.to have_enqueued_job(Receipt::SuggestPairingsJob)
      expect(receipt.original_file).not_to be_attached
      perform_enqueued_jobs(only: Receipt::SuggestPairingsJob)
      expect(seen).to eq([true, true])
    end

    it "can be undone, and doesn't rotate again afterwards" do
      receipt = receipt_turned(90)
      upload = receipt.original_file.blob

      receipt.restore_original_file!
      expect(receipt.reload.file.blob).to eq(upload)

      expect(receipt.auto_rotate!).to be(false)
      expect(receipt.reload.file.blob).to eq(upload)
    end

    it "leaves an upright receipt alone" do
      receipt = receipt_turned(0)

      expect(receipt.original_file).not_to be_attached
      expect(MiniMagick::Image.read(receipt.file.download).dimensions).to eq([542, 735])
    end

    it "changes nothing when the rotated copy can't be saved" do
      receipt = receipt_turned(0)
      upload = receipt.file.blob
      allow(ReceiptService::DetectRotation).to receive(:new).and_return(instance_double(ReceiptService::DetectRotation, run: 90))
      allow_any_instance_of(described_class).to receive(:save!).and_raise(ActiveRecord::RecordInvalid)

      expect(receipt.auto_rotate).to be(false)

      receipt.reload
      expect(receipt.file.blob).to eq(upload)
      expect(receipt.original_file).not_to be_attached
    end

    it "keeps a PNG a PNG when the upload has no file extension" do
      # SMS receipts are named like this
      receipt = new_receipt(io: ImageProcessing::MiniMagick.source(upright).rotate(90).call, filename: "SMS_2026-11-14").tap(&:save!)

      expect(receipt.original_file).to be_attached
      expect(MiniMagick::Image.read(receipt.file.download).type).to eq("PNG")
    end

    it "doesn't check copies of receipts again" do
      expect(ReceiptService::DetectRotation).not_to receive(:new)

      expect(receipt_turned(90, upload_method: :duplicate).auto_rotate).to be(false)
    end

    it "keeps the original, and the undo, on a copy of a rotated receipt" do
      receipt = receipt_turned(90)
      copy_to = create(:hcb_code)

      described_class.reupload(old_receiptable: receipt.receiptable, new_receiptable: copy_to)
      copy = described_class.where(receiptable: copy_to).sole

      expect(copy.file.blob).to eq(receipt.file.blob)
      expect(copy).to be_auto_rotated
      copy.restore_original_file!
      expect(copy.reload.file.blob).to eq(receipt.original_file.blob)
      expect(receipt.reload).to be_auto_rotated # undoing the copy leaves the first receipt alone
    end

    it "still saves a receipt whose image can't be read" do
      allow(Rails.error).to receive(:report)
      receipt = new_receipt(io: StringIO.new("not really a png"))

      expect { receipt.save! }.not_to raise_error
      expect(receipt.original_file).not_to be_attached
      expect(Rails.error).not_to have_received(:report)
    end

    it "does nothing if the receipt was deleted meanwhile" do
      receipt = receipt_turned(0)
      stale = described_class.find(receipt.id)
      allow(ReceiptService::DetectRotation).to receive(:new).and_return(instance_double(ReceiptService::DetectRotation, run: 90))
      allow(Rails.error).to receive(:report)
      receipt.destroy!

      expect { stale.auto_rotate }.not_to change(ActiveStorage::Attachment, :count)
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
    let(:receiptable) { create(:ledger_item) }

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
    let(:receiptable) { create(:hcb_code) }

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
    let(:uploader) { create(:user) }
    let(:charge) { create_settled_card_charge(user:, settled_at: 3.days.ago) }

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
end
