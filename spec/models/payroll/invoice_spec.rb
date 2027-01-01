# frozen_string_literal: true

require "rails_helper"

RSpec.describe Payroll::Invoice, type: :model do
  let_it_be(:event) { create(:event) }
  let_it_be(:payee) { create(:payee, event:) }
  let_it_be(:position) { create(:payroll_position, payee:, aasm_state: :onboarded) }
  let_it_be(:approver) { create(:user) }

  before do
    allow(User).to receive(:system_user).and_return(create(:user, email: User::SYSTEM_USER_EMAIL))
  end

  def build_invoice(**attrs)
    position.invoices.build(name: "Engineering hours", amount_cents: 1_000, currency: position.currency, start_date: position.start_date, end_date: position.start_date + 6.days, **attrs)
  end

  def stub_balance(cents)
    allow_any_instance_of(Event).to receive(:balance_available_v2_cents).and_return(cents)
  end

  describe "validations" do
    it "rejects non-positive amounts" do
      expect(build_invoice(amount_cents: 0)).not_to be_valid
      expect(build_invoice(amount_cents: -100)).not_to be_valid
    end

    it "requires a name on new invoices" do
      expect(build_invoice(name: "")).not_to be_valid
      expect(build_invoice(name: " ")).not_to be_valid
    end

    it "requires both dates on new invoices" do
      expect(build_invoice(start_date: nil)).not_to be_valid
      expect(build_invoice(end_date: nil)).not_to be_valid
    end

    it "rejects an end date before the start date but allows a single day" do
      expect(build_invoice(start_date: position.start_date + 2.days, end_date: position.start_date + 1.day)).not_to be_valid
      expect(build_invoice(end_date: position.start_date)).to be_valid
    end

    it "rejects dates outside the contract period, inclusive of its boundaries" do
      expect(build_invoice(start_date: position.start_date - 1.day)).not_to be_valid
      expect(build_invoice(end_date: position.end_date + 1.day)).not_to be_valid
      expect(build_invoice(start_date: position.start_date, end_date: position.end_date)).to be_valid
    end
  end

  describe "manager notification" do
    it "emails the manager when an invoice is left for review" do
      expect { build_invoice.save! }.to have_enqueued_mail(Payroll::InvoiceMailer, :submitted)
    end

    it "stays silent when the invoice was already approved before it committed" do
      stub_balance(100_00)
      invoice = build_invoice

      expect {
        ActiveRecord::Base.transaction do
          invoice.save!
          invoice.approve(reviewed_by: approver)
        end
      }.to have_enqueued_mail(Payroll::InvoiceMailer, :submitted).exactly(0).times
    end
  end

  describe "#approve" do
    it "refuses to pay an invoice the event can't cover, leaving it reviewable" do
      stub_balance(999)
      invoice = build_invoice.tap(&:save!)

      expect(invoice.approve(reviewed_by: approver)).to eq(false)
      expect(invoice.reload).to be_submitted
      expect(invoice.payment).to be_nil
    end

    it "pays only once when two requests approve the same invoice" do
      stub_balance(100_00)
      invoice = build_invoice.tap(&:save!)
      stale_copy = Payroll::Invoice.find(invoice.id)

      expect(invoice.approve(reviewed_by: approver)).to eq(true)
      expect { expect(stale_copy.approve(reviewed_by: approver)).to eq(false) }.not_to change(Payment, :count)
    end

    # Invoices from before dates existed, or whose contract was later shortened, must stay reviewable.
    it "still approves invoices that no longer satisfy the date rules" do
      stub_balance(100_00)
      legacy = build_invoice.tap(&:save!)
      legacy.update_columns(start_date: nil, end_date: nil)
      shortened = build_invoice(end_date: position.end_date).tap(&:save!)
      position.update_columns(end_date: position.start_date + 1.day)

      expect(legacy.approve(reviewed_by: approver)).to eq(true)
      expect(Payroll::Invoice.find(shortened.id).approve(reviewed_by: approver)).to eq(true)
    end
  end

  describe "#cancel" do
    it "cancels a submitted invoice" do
      invoice = build_invoice.tap(&:save!)

      expect(invoice.cancel).to eq(true)
      expect(invoice.reload).to be_canceled
      expect(invoice.canceled_at).to be_present
    end

    it "refuses to cancel an invoice that was already reviewed" do
      stub_balance(100_00)
      invoice = build_invoice.tap(&:save!)
      stale_copy = Payroll::Invoice.find(invoice.id)
      invoice.approve(reviewed_by: approver)

      expect(stale_copy.cancel).to eq(false)
      expect(invoice.reload).to be_approved
    end

    it "can't be reviewed once canceled, even from a stale copy" do
      stub_balance(100_00)
      invoice = build_invoice.tap(&:save!)
      stale_copy = Payroll::Invoice.find(invoice.id)
      invoice.cancel

      expect { expect(stale_copy.approve(reviewed_by: approver)).to eq(false) }.not_to change(Payment, :count)
      expect(Payroll::Invoice.find(invoice.id).reject(reviewed_by: approver)).to eq(false)
      expect(invoice.reload).to be_canceled
      expect(invoice.reviewed_by).to be_nil
    end
  end

  describe "#submitter", versioning: true do
    it "is whoever created the invoice, not whoever uploaded its files" do
      contractor = create(:user)
      invoice = PaperTrail.request(whodunnit: contractor.id) { build_invoice.tap(&:save!) }
      PaperTrail.request(whodunnit: approver.id) { invoice.update!(description: "Added a timesheet") }

      expect(invoice.submitter).to eq(contractor)
    end

    it "is nil when the invoice was created outside a request" do
      expect(build_invoice.tap(&:save!).submitter).to be_nil
    end
  end

  # Approving copies the files to the payment, so they're only open to change before then.
  describe "#locked?" do
    it "is false only while the invoice awaits review" do
      invoice = build_invoice.tap(&:save!)
      expect(invoice).not_to be_locked

      %w[approved rejected canceled].each do |state|
        invoice.aasm_state = state
        expect(invoice).to be_locked
      end
    end
  end
end
