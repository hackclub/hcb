# frozen_string_literal: true

require "rails_helper"

RSpec.describe IncreaseCheck do
  describe "ledger" do
    let_it_be(:event) { create(:event, :with_positive_balance) }

    def create_transfer
      IncreaseCheck.create!(
        event:,
        amount: 10_00,
        memo: "Venue deposit",
        payment_for: "Venue deposit",
        recipient_name: "Recipient",
        recipient_email: "recipient@example.com",
        address_line1: "1 Main St",
        address_city: "City",
        address_state: "CA",
        address_zip: "94000"
      )
    end

    it "writes the event's ledger" do
      expect(create_transfer.reload.ledger).to eq(event.ledger)
    end

    # Validation rather than a save, since a payment recipient can't move to
    # another organization.
    it "rewrites the ledger when the event changes" do
      transfer = create_transfer
      new_event = create(:event)

      transfer.event = new_event
      transfer.validate

      expect(transfer.ledger).to eq(new_event.ledger)
    end

    it "is invalid without a ledger" do
      transfer = create_transfer
      transfer.ledger = nil

      expect(transfer).not_to be_valid
      expect(transfer.errors[:ledger]).to include("must exist")
    end
  end

  describe "#send_check!" do
    let_it_be(:event) { create(:event, :with_positive_balance) }

    def send_check(recipient_company:)
      check = IncreaseCheck.create!(
        event:,
        amount: 10_00,
        memo: "Venue deposit",
        payment_for: "Venue deposit",
        recipient_name: "Recipient",
        recipient_email: "recipient@example.com",
        recipient_company:,
        address_line1: "1 Main St",
        address_city: "City",
        address_state: "CA",
        address_zip: "94000"
      )
      sent = nil
      allow(ColumnService).to receive(:post) do |url, params|
        sent = params if url == "/transfers/checks/issue"
        # Also answers the account number that sending the check creates.
        { "id" => "col_#{check.id}", "status" => "issued", "account_number" => "987654321012", "routing_number" => "121145349" }
      end
      check.send_check!(approved_by: create(:user))

      sent[:mail_check_request]
    end

    it "mails the check to the recipient's company" do
      expect(send_check(recipient_company: "Hack Club")[:payee_company]).to eq("Hack Club")
    end

    # Faraday form-encodes a nil value as an empty key, so leave it out instead.
    it "leaves out the company when there is none" do
      expect(send_check(recipient_company: " ")).not_to have_key(:payee_company)
    end

    it "rejects companies longer than Column allows" do
      check = IncreaseCheck.new(event:, amount: 10_00, recipient_company: "x" * 40)
      check.validate
      expect(check.errors[:recipient_company]).to be_empty

      check.recipient_company = "x" * 41
      check.validate
      expect(check.errors[:recipient_company]).to be_present
    end
  end

  describe "public activity" do
    let_it_be(:event) { create(:event, :with_positive_balance) }
    let_it_be(:check) do
      IncreaseCheck.create!(
        event:,
        user: create(:user),
        amount: 10_00,
        memo: "Venue deposit",
        payment_for: "Venue deposit",
        recipient_name: "Recipient",
        recipient_email: "recipient@example.com",
        address_line1: "1 Main St",
        address_city: "City",
        address_state: "CA",
        address_zip: "94000"
      )
    end

    def activities(key)
      PublicActivity::Activity.where(trackable: check, key:)
    end

    describe "#mark_rejected!" do
      it "credits the rejection to whoever rejected it, not the sender" do
        admin = create(:user, :make_admin)

        PublicActivity.with_tracking { check.mark_rejected!(admin) }

        expect(activities("increase_check.rejected").sole.owner).to eq(admin)
      end

      it "logs the rejection with no owner when nobody is given" do
        PublicActivity.with_tracking { check.mark_rejected! }

        expect(activities("increase_check.rejected").sole.owner).to be_nil
      end
    end

    describe "#cancel!" do
      it "credits the rejection of a pending check to whoever canceled it" do
        canceler = create(:user)

        PublicActivity.with_tracking { check.cancel!(canceler) }

        expect(check).to be_rejected
        expect(activities("increase_check.rejected").sole.owner).to eq(canceler)
      end
    end

    describe "#send_check!" do
      before do
        allow(ColumnService).to receive(:post).with(/\/account-numbers\z/, anything).and_return(
          { "id" => "acno_1234", "account_number" => "1234", "routing_number" => "1234", "bic" => "1234" }
        )
      end

      context "when Column issues the check" do
        before do
          allow(ColumnService).to receive(:post).with("/transfers/checks/issue", anything).and_return(
            { "id" => "chkt_1234", "status" => "issued", "delivery_status" => "created" }
          )
        end

        it "credits the approval to the given user" do
          admin = create(:user, :make_admin)

          PublicActivity.with_tracking { check.send_check!(approved_by: admin) }

          activity = activities("increase_check.approved").sole
          expect(activity.owner).to eq(admin)
          expect(activity.event_id).to eq(event.id)
        end

        it "credits the approval to the system user by default" do
          system_user = create(:user, email: User::SYSTEM_USER_EMAIL)
          allow(User).to receive(:system_user).and_return(system_user)

          PublicActivity.with_tracking { check.send_check! }

          expect(activities("increase_check.approved").sole.owner).to eq(system_user)
        end
      end

      it "logs nothing when Column fails to issue the check" do
        allow(ColumnService).to receive(:post).with("/transfers/checks/issue", anything).and_raise(Faraday::BadRequestError, "nope")

        PublicActivity.with_tracking do
          expect { check.send_check!(approved_by: create(:user)) }.to raise_error(Faraday::BadRequestError)
        end

        expect(check.reload).to be_pending
        expect(activities("increase_check.approved")).to be_empty
      end
    end

    describe "when Column settles the check" do
      it "logs a deposited activity with no owner" do
        check.update!(aasm_state: :approved, column_id: "chkt_1234", column_status: "issued")

        PublicActivity.with_tracking { check.update!(column_status: "settled") }

        activity = activities("increase_check.deposited").sole
        expect(activity.owner).to be_nil
        expect(activity.event_id).to eq(event.id)
      end
    end
  end

  describe "lifecycle timestamps" do
    let_it_be(:event) { create(:event, :with_positive_balance) }
    let(:check) do
      IncreaseCheck.create!(
        event:,
        amount: 10_00,
        memo: "Venue deposit",
        payment_for: "Venue deposit",
        recipient_name: "Recipient",
        recipient_email: "recipient@example.com",
        address_line1: "1 Main St",
        address_city: "City",
        address_state: "CA",
        address_zip: "94000"
      )
    end
    let(:timestamps) { %i[sent_at completed_at rejected_at canceled_at failed_at returned_at] }

    def recorded = timestamps.select { |name| check.reload[name].present? }

    def approve(**attributes)
      check.update!(column_id: "chkt_1234", **attributes)
      check.mark_approved!
    end

    it "records when a check issued by Column is approved, not while it's in review" do
      check.update!(column_id: "chkt_1234", column_status: "issued")
      expect(recorded).to be_empty

      check.mark_approved!
      expect(recorded).to eq([:sent_at])
    end

    it "records nothing more for a check Column is still preparing" do
      approve(column_status: "initiated")

      expect(check.approved_at).to be_present
      expect(recorded).to be_empty
    end

    {
      "settled"                 => :completed_at,
      "stopped"                 => :canceled_at,
      "rejected"                => :failed_at,
      "second_return"           => :returned_at,
      "user_initiated_returned" => :returned_at,
    }.each do |status, timestamp|
      it "records #{timestamp} when Column reports #{status}" do
        approve(column_status: "issued")
        check.update!(column_status: status)

        expect(recorded).to contain_exactly(:sent_at, timestamp)
      end
    end

    it "records the statuses of checks sent through Increase" do
      check.mark_approved!
      check.update!(increase_status: "mailed")
      check.update!(increase_status: "deposited")

      expect(recorded).to eq([:sent_at, :completed_at])
    end

    it "keeps the first time a stage was reached" do
      freeze_time
      approve(column_status: "issued")
      sent_at = Time.current

      travel 1.day
      check.update!(column_status: "pending_deposit")

      expect(check.reload.sent_at).to eq(sent_at)
    end

    it "doesn't date an old status to an unrelated change" do
      approve(column_status: "settled")
      check.update_columns(completed_at: nil)

      check.update!(column_status: "user_initiated_return_submitted")

      expect(check.reload.completed_at).to be_nil
    end

    it "records a rejection" do
      check.mark_rejected!(create(:user))

      expect(recorded).to eq([:rejected_at])
      expect(check.canceled_by).to be_nil
    end

    it "records who canceled it" do
      canceler = create(:user)
      check.cancel!(canceler)

      expect(check.reload).to have_attributes(canceled_at: be_present, canceled_by: canceler)
    end

    it "has a timestamp for every provider status past being prepared" do
      preparing = %w[initiated pending_approval pending_submission submitting submitted pending_mailing requires_attention]
      covered = IncreaseCheck::COLUMN_STATUS_TIMESTAMPS.keys | IncreaseCheck::INCREASE_STATUS_TIMESTAMPS.keys

      expect(covered).to match_array((IncreaseCheck.column_statuses.keys | IncreaseCheck.increase_statuses.keys) - preparing)
    end
  end
end
