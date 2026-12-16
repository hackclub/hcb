# frozen_string_literal: true

require "rails_helper"

RSpec.describe Reimbursement::Report, type: :model do
  def build_ach
    LegalEntity::PayoutMethod::AchTransfer.new(account_number: "12345678", routing_number: "021000021")
  end

  describe "validations" do
    context "when backed by a card grant" do
      # The card_grant factory's after_create :transfer_money callback runs
      # DisbursementService::Create, which requires a funded source event.
      # These specs only care about the card_grant FK, not real disbursement
      # mechanics, so we stub the callback the same way spec/models/card_grant_spec.rb does.
      before do
        allow_any_instance_of(CardGrant).to receive(:transfer_money)
      end

      it "rejects event_id changes" do
        source_event = create(:event)
        destination_event = create(:event)
        user = create(:user)
        card_grant = create(:card_grant, event: source_event, user:, sent_by: user)
        report = create(:reimbursement_report, user:, event: source_event, card_grant:)

        report.event = destination_event

        expect(report.valid?(:update)).to be(false)
        expect(report.errors[:base]).to include(/card grant/i)
      end

      it "permits updates that do not change the event" do
        source_event = create(:event)
        user = create(:user)
        card_grant = create(:card_grant, event: source_event, user:, sent_by: user)
        report = create(:reimbursement_report, user:, event: source_event, card_grant:, name: "Old Name")

        report.name = "New Name"

        expect(report.valid?(:update)).to be(true)
      end
    end

    context "when not backed by a card grant" do
      it "permits event_id changes at the model layer" do
        source_event = create(:event)
        destination_event = create(:event)
        user = create(:user)
        report = create(:reimbursement_report, user:, event: source_event)

        report.event = destination_event

        expect(report.valid?(:update)).to be(true)
      end
    end
  end

  describe ".search" do
    let!(:report) do
      user = create(:user, full_name: "Orpheus Dinosaur", email: "orpheus@hackclub.com")
      create(:reimbursement_report, user:, name: "Sticker printing")
    end

    it "matches on the reimbursee's email" do
      expect(described_class.search("orpheus@hackclub.com")).to eq([report])
      expect(described_class.search("@hackclub.com")).to eq([report])
    end

    it "matches on the reimbursee's full name" do
      expect(described_class.search("dinosaur")).to eq([report])
    end

    it "matches on the report name" do
      expect(described_class.search("sticker")).to eq([report])
    end

    it "returns nothing when there's no match" do
      expect(described_class.search("nobody@example.com")).to be_empty
    end
  end

  describe "payout method association" do
    let(:user) { create(:user) }

    describe "setting the payout method on create" do
      it "sets the user's default payout method on the report" do
        pm = user.personal_legal_entity.payout_methods.create!(default: true, details: build_ach)

        report = create(:reimbursement_report, user:)

        expect(report.legal_entity_payout_method).to eq(pm)
        expect(report.payout_method).to eq(pm)
      end

      it "leaves the column null when the user has no default" do
        report = create(:reimbursement_report, user:)

        expect(report.legal_entity_payout_method).to be_nil
      end

      it "does not overwrite an explicitly-assigned payout method" do
        default_pm = user.personal_legal_entity.payout_methods.create!(default: true, details: build_ach)
        other_pm = user.personal_legal_entity.payout_methods.create!(default: false, details: build_ach)

        report = create(:reimbursement_report, user:, legal_entity_payout_method: other_pm)

        expect(report.legal_entity_payout_method).to eq(other_pm)
        expect(report.legal_entity_payout_method).not_to eq(default_pm)
      end
    end

    describe "#payout_method" do
      it "returns the method set on the report even after the user's default changes" do
        original_pm = user.personal_legal_entity.payout_methods.create!(default: true, details: build_ach)
        report = create(:reimbursement_report, user:)

        user.personal_legal_entity.payout_methods.create!(default: true, details: build_ach)

        expect(report.reload.payout_method).to eq(original_pm)
      end
    end
  end

  describe "#retryable?" do
    let(:user) { create(:user) }

    before do
      create(:event, :with_positive_balance, id: EventMappingEngine::EventIds::REIMBURSEMENT_CLEARING)
    end

    def report_with_failed_payout(payout_method)
      report = create(:reimbursement_report, user:, legal_entity_payout_method: payout_method, currency: payout_method.currency)
      Reimbursement::PayoutHolding.create!(report:, amount_cents: 10_00, aasm_state: :settled).tap do |payout_holding|
        payout_holding.mark_sent!
        payout_holding.mark_failed!
      end
      report
    end

    it "is true for a failed payout to a supported method" do
      payout_method = user.personal_legal_entity.payout_methods.create!(default: true, details: build_ach)

      expect(report_with_failed_payout(payout_method)).to be_retryable
    end

    it "is false when the payout has not failed" do
      user.personal_legal_entity.payout_methods.create!(default: true, details: build_ach)
      report = create(:reimbursement_report, user:)
      Reimbursement::PayoutHolding.create!(report:, amount_cents: 10_00, aasm_state: :settled)

      expect(report).not_to be_retryable
    end

    it "is false once the payout method has been removed" do
      payout_method = user.personal_legal_entity.payout_methods.create!(default: true, details: build_ach)
      report = report_with_failed_payout(payout_method)

      payout_method.archive!

      expect(report.reload).not_to be_retryable
    end

    it "is true for a Wise payout, which the admin button excludes separately" do
      payout_method = user.personal_legal_entity.payout_methods.create!(default: true, details: build(:wise_transfer_payout_method_details))

      expect(report_with_failed_payout(payout_method)).to be_retryable
    end
  end

  describe "submitting" do
    let(:user) { create(:user) }
    let(:report) do
      user.personal_legal_entity.payout_methods.create!(default: true, details: build_ach)
      create(:reimbursement_report, user:)
    end

    def add_expense(**attributes)
      expense = report.expenses.create!(value: 12.34, memo: "Stickers", **attributes)
      ReceiptService::Create.new(
        receiptable: expense,
        uploader: user,
        attachments: [file_fixture("receipt.png")],
        upload_method: :receipts_page
      ).run!
      expense
    end

    it "requires every expense to have a category" do
      add_expense(transaction_category_slug: "project-supplies")
      uncategorized = add_expense

      expect(report.missing_categories?).to be(true)
      expect(report.may_mark_submitted?).to be(false)

      uncategorized.update!(transaction_category_slug: "prizes")

      expect(report.missing_categories?).to be(false)
      expect(report.may_mark_submitted?).to be(true)
    end

    context "when the payout method is a Wise transfer in an unsupported currency" do
      let(:report) do
        details = create(:wise_transfer_payout_method_details, currency: "CNY", account_type: "alipay", allow_unsupported_recipient: true)
        user.personal_legal_entity.payout_methods.create!(default: true, details:)
        create(:reimbursement_report, user:, currency: "CNY")
      end

      it "can't be submitted as a new report" do
        add_expense(transaction_category_slug: "project-supplies")

        expect(report.unsupported_payout_method?).to be(true)
        expect(report.may_mark_submitted?).to be(false)
      end

      it "doesn't block a report that was already submitted" do
        add_expense(transaction_category_slug: "project-supplies")
        report.update_columns(aasm_state: "reimbursement_requested")

        expect(report.unsupported_payout_method?).to be(false)
        expect(report.may_mark_submitted?).to be(true)
      end
    end

    it "does not require a category on fees" do
      add_expense(transaction_category_slug: "project-supplies")
      report.expenses.create!(value: 1, memo: "Wise fee", type: Reimbursement::Expense::Fee.name)

      expect(report.missing_categories?).to be(false)
    end
  end

  describe "the invitation email" do
    it "is sent when somebody else invited the user" do
      inviter = create(:user)

      expect {
        create(:reimbursement_report, user: create(:user), inviter:)
      }.to have_enqueued_mail(ReimbursementMailer, :invitation)
    end

    it "is not sent when the user created the report themselves" do
      user = create(:user)

      expect {
        create(:reimbursement_report, user:, inviter: user)
      }.not_to have_enqueued_mail(ReimbursementMailer, :invitation)
    end

    # Eventless draft reports come in from Discord, SMS, and email, and the
    # invitation email is event-scoped from its subject line down. Enqueuing it
    # for one raised NoMethodError on nil in the mail delivery job.
    it "is not sent for an eventless draft report" do
      expect {
        create(:reimbursement_report, user: create(:user), event: nil, inviter: nil)
      }.not_to have_enqueued_mail(ReimbursementMailer, :invitation)
    end
  end

  describe "eventless draft reports" do
    it "handles event-dependent helpers without raising" do
      report = create(:reimbursement_report, user: create(:user), event: nil)

      expect(report.team_review_required?).to be(false)
      expect(report.reviewer_selectable?).to be(false)
      expect(report.reviewer_assignable_by_creator?).to be(false)
      expect(report.assigned_reviewer_required?).to be(false)
      expect(report.eligible_reviewers).to be_empty
      expect(report.minimum_wire_amount_cents).to be_nil
      expect(report.below_minimum_amount?).to be_falsey
      expect(report.wise_transfer_may_exceed_balance?).to be(false)
      expect(report.may_mark_submitted?).to be(false)
    end

    it "renders the rejection email without an event" do
      report = create(:reimbursement_report, user: create(:user), event: nil)

      mail = ReimbursementMailer.with(report:).rejected

      expect(mail.body.encoded).to include("HCB team")
    end
  end

  describe "#expenses_missing_category" do
    it "returns non-fee expenses without a category" do
      report = create(:reimbursement_report)
      uncategorized = create(:reimbursement_expense, report:, transaction_category_slug: nil)
      create(:reimbursement_expense, report:, transaction_category_slug: "software-subscriptions")

      expect(report.expenses_missing_category).to contain_exactly(uncategorized)
      expect(report.missing_categories?).to be(true)
      expect(uncategorized.missing_category?).to be(true)
    end

    it "is empty when every expense has a category" do
      report = create(:reimbursement_report)
      create(:reimbursement_expense, report:, transaction_category_slug: "travel")

      expect(report.expenses_missing_category).to be_empty
      expect(report.missing_categories?).to be(false)
    end
  end
  describe "#convert_to_wise_transfer!" do
    let(:user) { create(:user) }
    let(:event) { create(:event, :with_positive_balance) }
    let(:report) do
      user.personal_legal_entity.payout_methods.create!(
        default: true,
        details: LegalEntity::PayoutMethod::WiseTransfer.new(
          address_line1: "1 Main St", address_city: "London", address_state: "England",
          address_postal_code: "SW1A 1AA", recipient_country: 1, currency: "GBP"
        )
      )
      create(:reimbursement_report, user:, event:, currency: "GBP", aasm_state: :reimbursement_requested)
    end

    before do
      allow(User).to receive(:system_user).and_return(create(:user, email: User::SYSTEM_USER_EMAIL))
      allow(WiseTransfer).to receive(:generate_quote) { |money| Money.from_amount(money.amount * 2, "USD") }
    end

    it "copies the expenses' receipts onto the Wise transfer's ledger item" do
      expense = report.expenses.create!(value: 12.34, memo: "Stickers", aasm_state: :approved)
      ReceiptService::Create.new(
        receiptable: expense,
        uploader: user,
        attachments: [file_fixture("receipt.png")],
        upload_method: :receipts_page
      ).run!

      wise_transfer = report.convert_to_wise_transfer!(as: user)

      expect(report.reload).to be_rejected
      hcb_code = wise_transfer.local_hcb_code.reload
      expect(hcb_code.ledger_item).to be_present
      expect(hcb_code.ledger_item.receipts.count).to eq(1)
      expect(Receipt.where(receiptable: hcb_code)).to be_empty
    end

    it "doesn't email the submitter that the report was rejected" do
      report.expenses.create!(value: 12.34, memo: "Stickers", aasm_state: :approved)

      expect { report.convert_to_wise_transfer!(as: user) }.not_to have_enqueued_mail(ReimbursementMailer, :rejected)
    end

    it "doesn't log the report as rejected" do
      report.expenses.create!(value: 12.34, memo: "Stickers", aasm_state: :approved)

      PublicActivity.with_tracking { report.convert_to_wise_transfer!(as: user) }

      expect(report.reload).to be_rejected
      expect(PublicActivity::Activity.where(trackable: report, key: "reimbursement_report.rejected")).to be_empty
    end
  end

  describe "activity tracking" do
    let(:user) { create(:user) }
    let(:event) { create(:event, :with_positive_balance, organizers: [user]) }
    let(:report) do
      user.personal_legal_entity.payout_methods.create!(default: true, details: build_ach)
      create(:reimbursement_report, user:, event:)
    end

    around { |example| PublicActivity.with_tracking { example.run } }

    def activities(key)
      PublicActivity::Activity.where(trackable: report, key: "reimbursement_report.#{key}")
    end

    describe "submitting" do
      before do
        expense = report.expenses.create!(value: 12.34, memo: "Stickers", transaction_category_slug: "project-supplies")
        ReceiptService::Create.new(
          receiptable: expense,
          uploader: user,
          attachments: [file_fixture("receipt.png")],
          upload_method: :receipts_page
        ).run!
      end

      it "logs a submitted activity when no team review is needed" do
        report.mark_submitted!

        expect(activities(:submitted).sole).to have_attributes(owner: user, recipient: event, event_id: event.id)
        expect(activities(:review_requested)).to be_empty
      end

      it "logs only a review request when team review is needed" do
        event.update!(reimbursements_require_organizer_peer_review: true)
        create(:organizer_position, event:)

        report.mark_submitted!

        expect(activities(:review_requested).count).to eq(1)
        expect(activities(:submitted)).to be_empty
      end
    end

    describe "approving" do
      before do
        report.update_columns(aasm_state: "reimbursement_requested")
        report.expenses.create!(value: 12.34, memo: "Stickers", transaction_category_slug: "project-supplies", aasm_state: :approved)
        allow(report).to receive(:reimburse!)
      end

      it "logs an approved activity owned by whoever approved it" do
        approver = create(:user)

        report.mark_reimbursement_approved!(approved_by: approver)

        expect(activities(:approved).sole).to have_attributes(owner: approver, recipient: user, event_id: event.id)
      end

      it "requires an approver, and leaves the report unapproved without one" do
        expect { report.mark_reimbursement_approved! }.to raise_error(KeyError, /approved_by/)

        expect(report.reload).to be_reimbursement_requested
        expect(activities(:approved)).to be_empty
      end
    end

    describe "rejecting" do
      it "logs a rejected activity owned by whoever rejected it" do
        rejecter = create(:user)

        report.mark_rejected!(rejected_by: rejecter)

        expect(activities(:rejected).sole).to have_attributes(owner: rejecter, recipient: user, event_id: event.id)
      end

      it "requires a rejecter, and leaves the report open without one" do
        report.update_columns(aasm_state: "submitted")

        expect { report.mark_rejected! }.to raise_error(KeyError, /rejected_by/)

        expect(report.reload).to be_submitted
        expect(activities(:rejected)).to be_empty
      end
    end

    it "waits for the payout to be sent before logging the report as reimbursed" do
      create(:event, id: EventMappingEngine::EventIds::REIMBURSEMENT_CLEARING)
      report.update_columns(aasm_state: "reimbursement_requested")
      report.expenses.create!(value: 12.34, memo: "Stickers", transaction_category_slug: "project-supplies", aasm_state: :approved)

      report.mark_reimbursement_approved!(approved_by: create(:user))

      expect(report.reload).to be_reimbursed
      expect(activities(:approved).count).to eq(1)
      expect(activities(:reimbursed)).to be_empty
    end

    it "credits the reversed activity to whoever reversed the report" do
      report.update_columns(aasm_state: "reimbursed")
      admin = create(:user, :make_admin)

      report.mark_reversed!(reversed_by: admin)

      expect(activities(:reversed).sole).to have_attributes(owner: admin, recipient: user, event_id: event.id)
    end

    it "credits HCB for a reversal nobody is named for" do
      report.update_columns(aasm_state: "reimbursed")
      system_user = create(:user, email: User::SYSTEM_USER_EMAIL)
      allow(User).to receive(:system_user).and_return(system_user)

      report.mark_reversed!

      expect(activities(:reversed).sole.owner).to eq(system_user)
    end
  end

  describe "#team_review_required?" do
    it "is false for a sole manager even when peer review is enabled and non-managers belong to the organization" do
      event = create(:event, reimbursements_require_organizer_peer_review: true)
      manager = create(:user)
      member = create(:user)
      reader = create(:user)
      create(:organizer_position, user: manager, event:, role: :manager)
      create(:organizer_position, user: member, event:, role: :member)
      create(:organizer_position, user: reader, event:, role: :reader)

      report = create(:reimbursement_report, user: manager, event:)

      expect(report.team_review_required?).to be(false)
    end

    it "is true for a manager when peer review is enabled and another manager belongs to the organization" do
      event = create(:event, reimbursements_require_organizer_peer_review: true)
      manager = create(:user)
      other_manager = create(:user)
      create(:organizer_position, user: manager, event:, role: :manager)
      create(:organizer_position, user: other_manager, event:, role: :manager)

      report = create(:reimbursement_report, user: manager, event:)

      expect(report.team_review_required?).to be(true)
    end

    it "is true for a sole direct manager of a sub-organization when a parent organization has another manager" do
      parent = create(:event)
      event = create(:event, parent:, reimbursements_require_organizer_peer_review: true)
      manager = create(:user)
      parent_manager = create(:user)
      create(:organizer_position, user: manager, event:, role: :manager)
      create(:organizer_position, user: parent_manager, event: parent, role: :manager)

      report = create(:reimbursement_report, user: manager, event:)

      expect(report.team_review_required?).to be(true)
    end

    it "is false when the same user is the only manager on both the organization and its parent" do
      parent = create(:event)
      event = create(:event, parent:, reimbursements_require_organizer_peer_review: true)
      manager = create(:user)
      create(:organizer_position, user: manager, event:, role: :manager)
      create(:organizer_position, user: manager, event: parent, role: :manager)

      report = create(:reimbursement_report, user: manager, event:)

      expect(report.team_review_required?).to be(false)
    end
  end

  describe "#committed_amount_cents" do
    let(:event) { create(:event) }
    let(:user) { create(:user) }

    def report_with_expense(aasm_state, cents, maximum_amount_cents: nil, expense_state: :approved)
      report = create(:reimbursement_report, user:, event:, aasm_state:, maximum_amount_cents:)
      create(:reimbursement_expense, report:, value: cents / 100.0, aasm_state: expense_state) if cents.positive?
      report
    end

    context "when the report is a draft with a maximum" do
      it "reports the maximum even though nothing has been filed" do
        report = report_with_expense(:draft, 0, maximum_amount_cents: 50_000)

        expect(report.amount_cents).to eq(0)
        expect(report.committed_amount_cents).to eq(50_000)
      end

      it "reports the maximum rather than the expenses filed under it" do
        report = report_with_expense(:draft, 8_000, maximum_amount_cents: 50_000, expense_state: :pending)

        expect(report.committed_amount_cents).to eq(50_000)
      end

      # `submit` is guarded on `!exceeds_maximum_amount?`, so an over-maximum
      # report is a state reports sit in rather than pass through.
      it "reports the maximum rather than expenses filed above it" do
        report = report_with_expense(:draft, 70_000, maximum_amount_cents: 50_000, expense_state: :pending)

        expect(report.amount_cents).to eq(70_000)
        expect(report.committed_amount_cents).to eq(50_000)
      end

      it "leaves `exceeds_maximum_amount?` reading the filed expenses" do
        report = report_with_expense(:draft, 70_000, maximum_amount_cents: 50_000, expense_state: :pending)

        expect(report).to be_exceeds_maximum_amount
      end

      # `exceeds_maximum_amount?` skips non-USD reports, but ops check the Wise
      # total against the maximum before approving the transfer, so it binds
      # here too. `maximum_amount_cents` is denominated in USD.
      it "reports the maximum on a non-USD report" do
        report = report_with_expense(:draft, 8_000, maximum_amount_cents: 50_000, expense_state: :pending)
        report.update!(currency: "EUR")

        expect(report.committed_amount_cents).to eq(50_000)
      end
    end

    context "when the report has no maximum" do
      it "matches the expenses filed on a draft" do
        report = report_with_expense(:draft, 8_000, expense_state: :pending)

        expect(report.committed_amount_cents).to eq(report.amount_cents)
        expect(report.committed_amount_cents).to eq(8_000)
      end
    end

    context "when the report is past draft" do
      it "matches `amount_cents` once submitted, maximum or not" do
        report = report_with_expense(:submitted, 5_000, maximum_amount_cents: 50_000, expense_state: :pending)

        expect(report.committed_amount_cents).to eq(5_000)
      end

      it "matches `amount_cents` once reimbursement has been requested" do
        report = report_with_expense(:reimbursement_requested, 10_000, maximum_amount_cents: 50_000)

        expect(report.committed_amount_cents).to eq(10_000)
      end

      # A manager can lower the maximum while the report is submitted.
      it "caps a submitted report at a maximum lowered below what was filed" do
        report = report_with_expense(:submitted, 70_000, maximum_amount_cents: 50_000, expense_state: :pending)

        expect(report.committed_amount_cents).to eq(50_000)
      end
    end

    context "when the report is non-USD and past draft" do
      def eur_report(maximum_amount_cents: nil)
        report = report_with_expense(:submitted, 70_000, maximum_amount_cents:, expense_state: :pending)
        report.update!(currency: "EUR")
        allow(report).to receive(:cached_wise_transfer_quote_amount).and_return(Money.from_cents(80_000, "USD"))
        report
      end

      it "reports the Wise quote in USD cents" do
        expect(eur_report.committed_amount_cents).to eq(80_000)
      end

      # The submit guard skips non-USD reports, so one can be submitted above its maximum.
      it "caps the Wise quote at the maximum" do
        expect(eur_report(maximum_amount_cents: 50_000).committed_amount_cents).to eq(50_000)
      end
    end
  end

  describe ".pending_breakdown" do
    let(:event) { create(:event) }
    let(:user) { create(:user) }

    def report_with_expense(aasm_state, cents, maximum_amount_cents: nil, expense_state: :approved, currency: "USD")
      report = create(:reimbursement_report, user:, event:, aasm_state:, maximum_amount_cents:, currency:)
      create(:reimbursement_expense, report:, value: cents / 100.0, aasm_state: expense_state) if cents.positive?
      report
    end

    it "buckets unpaid reports by stage and excludes reimbursed, rejected, and reversed reports" do
      report_with_expense(:draft, 0, maximum_amount_cents: 50_000)
      report_with_expense(:submitted, 3_000, expense_state: :pending)
      report_with_expense(:reimbursement_requested, 2_000)
      report_with_expense(:reimbursement_approved, 1_500, currency: "EUR")
      allow_any_instance_of(described_class).to receive(:cached_wise_transfer_quote_amount).and_return(Money.from_cents(1_800, "USD"))

      report_with_expense(:reimbursed, 4_000)
      report_with_expense(:rejected, 5_000)
      report_with_expense(:reversed, 6_000)

      expect(event.reimbursement_reports.pending_breakdown).to eq(
        draft: 50_000,
        submitted: 3_000,
        processing: 3_800
      )
    end
  end
end
