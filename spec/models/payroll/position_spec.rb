# frozen_string_literal: true

require "rails_helper"

RSpec.describe Payroll::Position, type: :model do
  describe "#status" do
    {
      "under_review" => :onboarding,
      "onboarding"   => :onboarding,
      "onboarded"    => :active,
      "expired"      => :completed,
    }.each do |aasm_state, expected|
      it "maps #{aasm_state} to #{expected}" do
        position = described_class.new(aasm_state:)
        expect(position.status).to eq(expected)
      end
    end
  end

  describe "#period_label" do
    it "returns nil when there is no start date" do
      expect(described_class.new(start_date: nil).period_label).to be_nil
    end

    it "shows a single date when there is no end date" do
      position = described_class.new(start_date: Date.new(2026, 4, 1))
      expect(position.period_label).to eq("Apr 1, 2026")
    end

    it "collapses to a single month when start and end fall in the same month" do
      position = described_class.new(start_date: Date.new(2026, 4, 1), end_date: Date.new(2026, 4, 28))
      expect(position.period_label).to eq("Apr 1–28, 2026")
    end

    it "shows a range within the same year" do
      position = described_class.new(start_date: Date.new(2026, 1, 1), end_date: Date.new(2026, 6, 30))
      expect(position.period_label).to eq("Jan 1 – Jun 30, 2026")
    end

    it "spans years when start and end fall in different years" do
      position = described_class.new(start_date: Date.new(2025, 12, 1), end_date: Date.new(2026, 2, 28))
      expect(position.period_label).to eq("Dec 1, 2025 – Feb 28, 2026")
    end
  end

  describe "date validations" do
    let_it_be(:payee) { create(:payee) }

    def build_position(**attrs)
      build(:payroll_position, payee:, **attrs)
    end

    it "requires the end date to be after the start date" do
      position = build_position(start_date: Date.current, end_date: Date.current)
      expect(position).to be_invalid
      expect(position.errors[:end_date]).to include("must be after the start date")
    end

    it "rejects a start date more than the max lead time in the future" do
      position = build_position(
        start_date: (Payroll::Position::MAX_START_LEAD_TIME.from_now + 1.day).to_date,
        end_date: (Payroll::Position::MAX_START_LEAD_TIME.from_now + 2.days).to_date
      )
      expect(position).to be_invalid
      expect(position.errors[:start_date]).to include("cannot be more than 6 months in the future")
    end

    it "rejects a duration longer than the max" do
      start_date = Date.current
      position = build_position(start_date:, end_date: start_date + Payroll::Position::MAX_DURATION + 1.day)
      expect(position).to be_invalid
      expect(position.errors[:end_date]).to include("cannot be more than 1 year after the start date")
    end

    it "accepts a valid window" do
      start_date = Date.current
      position = build_position(start_date:, end_date: start_date + 3.months)
      expect(position).to be_valid
    end
  end

  describe "onboarding" do
    let_it_be(:position) { create(:payroll_position, aasm_state: :onboarding) }

    describe "#onboarding_checklist" do
      it "lists the steps in the order they happen" do
        keys = position.onboarding_checklist.map { |step| step[:key] }
        expect(keys).to eq(%i[organizer_signature hcb_review tax_form contractor_signature payout_method])
      end

      it "says who each step is waiting on" do
        owners = position.onboarding_checklist.to_h { |step| [step[:key], step[:owner]] }
        expect(owners).to eq(
          organizer_signature: :organizer,
          hcb_review: :hcb,
          tax_form: :contractor,
          contractor_signature: :contractor,
          payout_method: :contractor
        )
      end
    end

    describe "the payout method step" do
      let_it_be(:payout_method) do
        position.legal_entity.payout_methods.create!(default: true, details: create(:wise_transfer_payout_method_details))
      end

      def payout_method_step
        position.onboarding_checklist.find { |step| step[:key] == :payout_method }
      end

      it "is complete with a payout method that's ready" do
        expect(payout_method_step[:complete]).to be(true)
      end

      it "isn't complete while the default payout method is missing a date of birth" do
        payout_method.details.update!(recipient_birthday: nil)

        expect(payout_method_step[:complete]).to be(false)
        expect(position.onboarding_complete?).to be(false)
      end

      it "isn't complete without a payout method" do
        payout_method.archive!

        expect(payout_method_step[:complete]).to be(false)
      end
    end

    describe "#onboarding_reminder_days" do
      it "nudges frequently at first, then every two weeks" do
        position = build(:payroll_position, start_date: Date.current, end_date: Date.current + 60.days)
        expect(position.onboarding_reminder_days).to eq([1, 2, 7, 14, 28, 42, 56])
      end

      it "stops at the position's end date rather than a fixed deadline" do
        position = build(:payroll_position, start_date: Date.current, end_date: Date.current + 10.days)
        expect(position.onboarding_reminder_days).to eq([1, 2, 7])
      end

      it "schedules nothing for a position that ends today" do
        position = build(:payroll_position, start_date: Date.current - 2.months, end_date: Date.current)
        expect(position.onboarding_reminder_days).to be_empty
      end
    end

    describe "#mark_onboarded" do
      it "cannot transition while an onboarding step is outstanding" do
        allow(position).to receive(:onboarding_complete?).and_return(false)
        expect(position.may_mark_onboarded?).to be(false)
      end

      it "transitions once every onboarding step is complete" do
        allow(position).to receive(:onboarding_complete?).and_return(true)
        expect { position.mark_onboarded! }.to change(position, :aasm_state).from("onboarding").to("onboarded")
      end
    end

    describe "#refresh_onboarding_state!" do
      it "advances an onboarding position to onboarded once complete" do
        allow(position).to receive(:onboarding_complete?).and_return(true)
        position.refresh_onboarding_state!
        expect(position).to be_onboarded
      end

      it "is a no-op while a step is still outstanding" do
        allow(position).to receive(:onboarding_complete?).and_return(false)
        position.refresh_onboarding_state!
        expect(position).to be_onboarding
      end

      it "does not advance a position that is still under review" do
        under_review = create(:payroll_position, aasm_state: :under_review)
        allow(under_review).to receive(:onboarding_complete?).and_return(true)
        under_review.refresh_onboarding_state!
        expect(under_review).to be_under_review
      end
    end
  end

  describe "#send_contract" do
    let_it_be(:payee) { create(:payee) }
    let_it_be(:position) { create(:payroll_position, payee:) }
    let_it_be(:organizer) { create(:user) }

    before do
      allow(User).to receive(:system_user).and_return(create(:user, email: User::SYSTEM_USER_EMAIL))
    end

    def stub_docuseal_create(submission_id: "STUBBED")
      stub_request(:post, "https://api.docuseal.co/submissions")
        .to_return(status: 201, body: [{ submission_id: }].to_json, headers: { content_type: "application/json" })
    end

    def stub_docuseal_fetch(submission_id: "STUBBED")
      stub_request(:get, "https://api.docuseal.co/submissions/#{submission_id}")
        .to_return(
          status: 200,
          body: { submitters: [{ role: "HCB", slug: "hcb-slug" }, { role: "Organizer", slug: "organizer-slug" }, { role: "Contractor", slug: "contractor-slug" }] }.to_json,
          headers: { content_type: "application/json" }
        )
    end

    it "creates and sends a contract to DocuSeal" do
      stub_docuseal_create
      stub_docuseal_fetch

      contract = position.send_contract(organizer_user: organizer)

      expect(contract).to be_sent
      expect(contract.party(:organizer).user).to eq(organizer)
    end

    it "voids the newly created contract and re-raises when DocuSeal is unreachable" do
      stub_request(:post, "https://api.docuseal.co/submissions").to_return(status: 500, body: "boom")

      expect { position.send_contract(organizer_user: organizer) }.to raise_error(Faraday::Error)

      contract = position.contracts.sole
      expect(contract).to be_voided
    end

    it "does not leave a stuck contract blocking a subsequent retry" do
      stub_request(:post, "https://api.docuseal.co/submissions").to_return(status: 500, body: "boom")
      expect { position.send_contract(organizer_user: organizer) }.to raise_error(Faraday::Error)
      expect(position.contracts.not_voided).to be_empty

      stub_request(:post, "https://api.docuseal.co/submissions").to_return(status: 201, body: [{ submission_id: "RETRY" }].to_json, headers: { content_type: "application/json" })
      stub_docuseal_fetch(submission_id: "RETRY")

      contract = position.send_contract(organizer_user: organizer)
      expect(contract).to be_sent
    end
  end

  describe "#on_contract_party_signed" do
    let_it_be(:payee) { create(:payee) }
    let_it_be(:position) { create(:payroll_position, payee:) }
    let_it_be(:organizer) { create(:user) }

    before do
      allow(User).to receive(:system_user).and_return(create(:user, email: User::SYSTEM_USER_EMAIL))

      stub_request(:post, "https://api.docuseal.co/submissions")
        .to_return(status: 201, body: [{ submission_id: "STUBBED" }].to_json, headers: { content_type: "application/json" })
      stub_request(:get, "https://api.docuseal.co/submissions/STUBBED")
        .to_return(
          status: 200,
          body: { submitters: [{ role: "HCB", slug: "hcb-slug" }, { role: "Organizer", slug: "organizer-slug" }, { role: "Contractor", slug: "contractor-slug" }] }.to_json,
          headers: { content_type: "application/json" }
        )
    end

    it "emails the contractor once HCB signs" do
      contract = position.send_contract(organizer_user: organizer)
      hcb_party = contract.party(:hcb)

      expect { hcb_party.mark_signed! }.to have_enqueued_mail(Payroll::PositionMailer, :onboarding)
    end

    it "does not schedule contract-specific signing reminders for the contractor once HCB signs" do
      contract = position.send_contract(organizer_user: organizer)
      hcb_party = contract.party(:hcb)

      expect { hcb_party.mark_signed! }.not_to have_enqueued_job(Contract::Party::ReminderJob)
    end

    it "schedules onboarding reminders for the contractor once HCB signs" do
      contract = position.send_contract(organizer_user: organizer)
      hcb_party = contract.party(:hcb)

      expect { hcb_party.mark_signed! }
        .to have_enqueued_job(Payroll::Position::OnboardingReminderJob)
        .exactly(position.onboarding_reminder_days.count).times
    end

    it "reports, but does not raise or roll back the signature, when notifying the contractor fails" do
      contract = position.send_contract(organizer_user: organizer)
      hcb_party = contract.party(:hcb)

      allow_any_instance_of(Contract::Party).to receive(:notify).and_raise(StandardError, "queue backend down")
      expect(Rails.error).to receive(:report)

      expect { hcb_party.mark_signed! }.not_to raise_error
      expect(hcb_party.reload).to be_signed
    end
  end

  describe "activity feed" do
    let(:payee) { create(:payee) }
    let(:organizer) { create(:user) }

    # Leaves out the create row the model tracks itself, so these specs see only the transition.
    def activities(position, key = nil)
      scope = PublicActivity::Activity.where(trackable: position).where.not(key: "payroll_position.create")
      key ? scope.where(key: "payroll_position.#{key}") : scope
    end

    it "logs creation itself, with no owner outside a request" do
      position = create(:payroll_position, payee:)

      expect(PublicActivity::Activity.where(trackable: position).sole)
        .to have_attributes(key: "payroll_position.create", owner: nil, event_id: payee.event.id)
    end

    around do |example|
      PublicActivity.with_tracking { example.run }
    end

    before do
      allow(User).to receive(:system_user).and_return(create(:user, email: User::SYSTEM_USER_EMAIL))

      stub_request(:post, "https://api.docuseal.co/submissions")
        .to_return(status: 201, body: [{ submission_id: "STUBBED" }].to_json, headers: { content_type: "application/json" })
      stub_request(:get, "https://api.docuseal.co/submissions/STUBBED")
        .to_return(
          status: 200,
          body: { submitters: [{ role: "HCB", slug: "hcb-slug" }, { role: "Organizer", slug: "organizer-slug" }, { role: "Contractor", slug: "contractor-slug" }] }.to_json,
          headers: { content_type: "application/json" }
        )
      stub_request(:delete, "https://api.docuseal.co/submissions/STUBBED").to_return(status: 200, body: "")
    end

    it "logs onboarded once, with no owner, however many times onboarding is refreshed" do
      position = create(:payroll_position, payee:, aasm_state: :onboarding)
      allow(position).to receive(:onboarding_complete?).and_return(true)

      2.times { position.refresh_onboarding_state! }

      expect(activities(position).sole).to have_attributes(key: "payroll_position.onboarded", owner: nil, event_id: payee.event.id)
    end

    it "logs expired with no owner" do
      position = create(:payroll_position, payee:, aasm_state: :onboarded)

      position.mark_expired!

      expect(activities(position).sole).to have_attributes(key: "payroll_position.expired", owner: nil, event_id: payee.event.id)
    end

    it "logs rejected with no owner when the contract is voided" do
      position = create(:payroll_position, payee:)
      contract = position.send_contract(organizer_user: organizer)
      position.update!(aasm_state: :under_review)

      contract.mark_voided!

      expect(position.reload).to be_rejected
      expect(activities(position).sole).to have_attributes(key: "payroll_position.rejected", owner: nil, event_id: payee.event.id)
    end

    it "logs exactly one terminated row, owned by whoever terminated, even though terminating voids the contract" do
      position = create(:payroll_position, payee:)
      position.send_contract(organizer_user: organizer)
      position.update!(aasm_state: :onboarding)

      position.mark_terminated!(organizer)

      expect(position.contracts.sole).to be_voided
      expect(activities(position).sole).to have_attributes(key: "payroll_position.terminated", owner: organizer, event_id: payee.event.id)
      expect(activities(position).sole.parameters[:from]).to eq("onboarding")
    end

    it "records that a terminated position was still a draft" do
      position = create(:payroll_position, payee:)

      position.mark_terminated!(organizer)

      expect(activities(position, :terminated).sole.parameters[:from]).to eq("draft")
    end

    it "still terminates, and reports the error, when logging fails" do
      position = create(:payroll_position, payee:, aasm_state: :onboarded)
      allow(position).to receive(:create_activity).and_raise(StandardError, "boom")
      expect(Rails.error).to receive(:report).with(an_instance_of(StandardError), hash_including(handled: true))

      expect { position.mark_terminated!(organizer) }.not_to raise_error
      expect(position.reload).to be_terminated
    end

    it "keeps the rate and the payee's email out of every row" do
      position = create(:payroll_position, payee:, aasm_state: :onboarded)
      position.mark_terminated!(organizer)

      expect(activities(position).sole.parameters.keys).to eq([:from])
    end
  end

  describe "final invoice grace period" do
    let(:position) { create(:payroll_position, aasm_state: :onboarded) }

    before do
      allow(User).to receive(:system_user).and_return(create(:user, email: User::SYSTEM_USER_EMAIL))
      position.update_columns(start_date: 60.days.ago.to_date, end_date: 10.days.ago.to_date)
    end

    def sql_queries_during(&block)
      queries = []
      callback = ->(*, payload) { queries << payload[:sql] unless payload[:name] == "SCHEMA" }
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record", &block)
      queries
    end

    def submit_invoice(**attrs)
      position.invoices.create!(name: "Final hours", amount_cents: 1_000, currency: position.currency, start_date: position.start_date, end_date: position.start_date, **attrs)
    end

    it "accepts invoices while active" do
      expect(position.accepting_invoices?).to eq(true)
    end

    it "accepts one invoice after expiring, until 30 days past the expiration" do
      freeze_time do
        position.mark_expired!

        expect(position.expired_at).to eq(Time.current)
        expect(position.final_invoice_deadline).to eq((Time.current + 30.days).end_of_day)
      end
      expect(position.accepting_invoices?).to eq(true)

      submit_invoice
      expect(position.accepting_invoices?).to eq(false)
      expect { submit_invoice }.to raise_error(ActiveRecord::RecordInvalid, /no longer accepting invoices/)
    end

    it "doesn't count invoices submitted before the position ended" do
      submit_invoice.update_column(:created_at, 15.days.ago)
      position.mark_expired!

      expect(position.accepting_invoices?).to eq(true)
    end

    it "allows resubmitting after the final invoice is rejected" do
      position.mark_expired!
      submit_invoice.update_column(:aasm_state, "rejected")

      expect(position.accepting_invoices?).to eq(true)
    end

    it "uses preloaded invoices without querying" do
      position.mark_expired!
      submit_invoice.update_column(:created_at, 15.days.ago)
      submit_invoice(name: "Rejected final").update_column(:aasm_state, "rejected")

      open_position = Payroll::Position.includes(:invoices).find(position.id)
      expect(sql_queries_during { expect(open_position.accepting_invoices?).to eq(true) }).to be_empty

      submit_invoice(name: "Final hours")
      used_position = Payroll::Position.includes(:invoices).find(position.id)
      expect(sql_queries_during { expect(used_position.accepting_invoices?).to eq(false) }).to be_empty
    end

    it "measures the grace period from when the position actually expired, not its end date" do
      position.update_columns(start_date: 90.days.ago.to_date, end_date: 31.days.ago.to_date)
      position.mark_expired!

      expect(position.accepting_invoices?).to eq(true)
    end

    it "closes once the grace period is over" do
      position.mark_expired!
      position.update_column(:expired_at, 31.days.ago)

      expect(position.accepting_invoices?).to eq(false)
    end

    it "falls back to the end date for positions expired without an expired_at" do
      position.update_columns(aasm_state: "expired", expired_at: nil)
      expect(position.final_invoice_deadline).to eq(position.end_date.end_of_day + 30.days)
      expect(position.accepting_invoices?).to eq(true)

      position.update_columns(start_date: 90.days.ago.to_date, end_date: 31.days.ago.to_date)
      expect(position.accepting_invoices?).to eq(false)
    end

    it "doesn't apply to terminated positions" do
      position.update_column(:aasm_state, "terminated")

      expect(position.accepting_invoices?).to eq(false)
    end

    it "emails the contractor when the position expires" do
      expect { position.mark_expired! }
        .to have_enqueued_mail(Payroll::PositionMailer, :ended)
    end
  end
end
