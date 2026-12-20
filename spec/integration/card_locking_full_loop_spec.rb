# frozen_string_literal: true

require "rails_helper"

RSpec::Matchers.define_negated_matcher :not_enqueue_job, :have_enqueued_job
RSpec::Matchers.define_negated_matcher :not_enqueue_mail, :have_enqueued_mail

RSpec.describe "Card locking, end to end", type: :model do
  include ActiveJob::TestHelper
  include_context "card locking charges"

  before do
    Flipper.enable(:card_locking)
    # The stage flag (enforcement start 2026-07-14) comes from the shared context.
  end

  # No mail, no SMS: the mailers and the SMS are all jobs. Checked per job
  # rather than as "no job at all": creating the charge's event mapping
  # broadcasts a Turbo refresh of the ledger, and Turbo debounces that
  # broadcast on a background thread, so its job can be enqueued at any point
  # in the next half second, including during the sweep.
  def expect_no_notification(&)
    expect(&).to not_enqueue_mail(CardLockingMailer).and(not_enqueue_job(User::SendSmsJob))
  end

  it "settles, sweeps a deadline, does not lock before it, locks after it via the cron, then unlocks on upload" do
    charge = nil

    # 1. A real charge settles with no receipt; the sweep sets settled_at + a 7-day
    #    (untrusted) deadline.
    travel_to Time.zone.parse("2026-10-01 09:00:00") do
      charge = create_settled_card_charge(user:, settled_at: Time.current)
      UserService::RefreshReceiptDeadlines.new(user:).run
      charge.reload
      expect(charge.receipt_due_at).to be_within(1.second).of(Time.current + 7.days)
    end

    # 2. Before the deadline, the recurring job must NOT lock.
    travel_to Time.zone.parse("2026-10-05 09:00:00") do
      User::UpdateCardLocking::RecurringJob.perform_now
      expect(user.reload.cards_locked?).to be(false)
    end

    # 3. After the deadline (due 2026-10-08), the recurring job locks (real overdue
    #    query + real service).
    travel_to Time.zone.parse("2026-10-09 09:00:00") do
      User::UpdateCardLocking::RecurringJob.perform_now
      expect(user.reload.cards_locked?).to be(true)
    end

    # 4. The cardholder uploads; the unlock fires on the upload path, not the cron.
    travel_to Time.zone.parse("2026-10-09 10:00:00") do
      perform_enqueued_jobs(only: User::UpdateCardLockingJob) do
        attach_receipt(charge, uploaded_by: user)
      end
      expect(charge.reload).not_to be_missing_receipt
      expect(user.reload.cards_locked?).to be(false) # card came back
    end
  end

  it "logs one lock however often it's swept, and one unlock once the last overdue receipt is in" do
    allow(User).to receive(:system_user).and_return(create(:user, email: User::SYSTEM_USER_EMAIL))
    activities = ->(key) { PublicActivity::Activity.where(recipient: user, key:) }
    first = second = nil

    PublicActivity.with_tracking do
      travel_to Time.zone.parse("2026-10-10 09:00:00") do
        first = create_settled_card_charge(user:, settled_at: Time.zone.parse("2026-10-01 09:00:00"))
        second = create_settled_card_charge(user:, settled_at: Time.zone.parse("2026-10-01 09:00:00"))
        [first, second].each { |charge| charge.update!(receipt_due_at: Time.zone.parse("2026-10-08 09:00:00")) }

        User::UpdateCardLocking::RecurringJob.perform_now
        User::UpdateCardLocking::RecurringJob.perform_now
        expect(user.reload.cards_locked?).to be(true)
        expect(activities.call("user.cards_locked").sole.parameters).to eq(overdue_count: 2)

        perform_enqueued_jobs(only: User::UpdateCardLockingJob) { attach_receipt(first, uploaded_by: user) }
        expect(user.reload.cards_locked?).to be(true)
        expect(activities.call("user.cards_unlocked")).to be_empty

        perform_enqueued_jobs(only: User::UpdateCardLockingJob) { attach_receipt(second, uploaded_by: user) }
        expect(user.reload.cards_locked?).to be(false)
        expect(activities.call("user.cards_unlocked").sole.parameters[:reason]).to eq("receipts")
      end
    end

    expect(PublicActivity::Activity.where(key: ["user.cards_locked", "user.cards_unlocked"]).pluck(:event_id)).to all(be_nil)
  end

  # Deadlines are materialized onto ledger items from scratch (nothing is copied
  # from HCB codes), so the first sweep after the move sees charges with no
  # deadline at all. It must not read that as "nothing overdue" and release
  # every locked cardholder with a "your cards work again".
  describe "the sweep that first materializes deadlines" do
    it "keeps a locked cardholder locked, without any notification" do
      travel_to Time.zone.parse("2026-10-10 09:00:00") do
        charge = create_settled_card_charge(user:, settled_at: 10.days.ago)
        user.update!(cards_locked: true)
        expect(charge.receipt_due_at).to be_nil

        expect_no_notification { User::UpdateCardLocking::RecurringJob.perform_now }

        expect(user.reload.cards_locked?).to be(true)
        expect(charge.reload.receipt_due_at).to be_within(1.second).of(10.days.ago + 7.days)
      end
    end

    it "gives an unlocked cardholder's old charge the 72-hour floor rather than locking on the spot" do
      travel_to Time.zone.parse("2026-10-10 09:00:00") do
        charge = create_settled_card_charge(user:, settled_at: 10.days.ago)

        expect_no_notification { User::UpdateCardLocking::RecurringJob.perform_now }

        expect(user.reload.cards_locked?).to be(false)
        expect(charge.reload.receipt_due_at).to be_within(1.second).of(72.hours.from_now)
      end
    end
  end
end
