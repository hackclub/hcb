# frozen_string_literal: true

require "rails_helper"

RSpec.describe UserService::UpdateCardLocking, type: :service do
  let(:user) { create(:user) }

  before do
    Flipper.enable(:card_locking)
  end

  it "locks and notifies when a charge is overdue" do
    allow(user).to receive(:card_locking_has_overdue_charge?).and_return(true)
    allow(user).to receive(:card_locking_overdue_charges).and_return(Ledger::Item.none)
    expect {
      described_class.new(user:).run
    }.to change { user.reload.cards_locked? }.from(false).to(true)
     .and have_enqueued_mail(CardLockingMailer, :cards_locked)
     .and have_enqueued_job(User::SendSmsJob)
  end

  it "always unlocks when nothing is overdue" do
    user.update!(cards_locked: true)
    allow(user).to receive(:card_locking_has_overdue_charge?).and_return(false)
    expect {
      described_class.new(user:).run
    }.to change { user.reload.cards_locked? }.from(true).to(false)
     .and have_enqueued_mail(CardLockingMailer, :cards_unlocked)
  end

  it "does NOT unlock in unlock_only mode while a charge is still overdue" do
    user.update!(cards_locked: true)
    allow(user).to receive(:card_locking_has_overdue_charge?).and_return(true)
    expect {
      described_class.new(user:, unlock_only: true).run
    }.not_to(change { user.reload.cards_locked? })
  end

  it "confirms progress by SMS when an upload still leaves charges overdue" do
    user.update!(cards_locked: true)
    allow(user).to receive(:card_locking_has_overdue_charge?).and_return(true)
    overdue = instance_double(ActiveRecord::Relation, exists?: true)
    allow(overdue).to receive(:count).and_return(2)
    allow(user).to receive(:card_locking_overdue_charges).and_return(overdue)

    expect {
      described_class.new(user:, unlock_only: true, notify_progress: true).run
    }.to have_enqueued_job(User::SendSmsJob)
    expect(user.reload.cards_locked?).to be(true)
  end

  it "stays silent on a plain unlock_only run that leaves charges overdue" do
    user.update!(cards_locked: true)
    allow(user).to receive(:card_locking_has_overdue_charge?).and_return(true)

    expect {
      described_class.new(user:, unlock_only: true).run
    }.not_to have_enqueued_job(User::SendSmsJob)
  end

  it "unlocks in unlock_only mode when nothing is overdue" do
    user.update!(cards_locked: true)
    allow(user).to receive(:card_locking_has_overdue_charge?).and_return(false)
    expect {
      described_class.new(user:, unlock_only: true).run
    }.to change { user.reload.cards_locked? }.from(true).to(false)
  end

  # The unlock decision is made on persisted deadlines. A charge that has not
  # been materialized yet (its settlement job still queued, or every charge
  # right after deadlines moved onto ledger items) has none, so without a
  # refresh it would read as on time and the cards would unlock with it overdue.
  describe "in unlock_only mode" do
    include_context "card locking charges"

    it "refreshes deadlines before deciding, so a charge with none yet keeps the cards locked" do
      charge = create_settled_card_charge(user:, settled_at: 10.days.ago)
      expect(charge.receipt_due_at).to be_nil
      user.update!(cards_locked: true)

      expect {
        described_class.new(user:, unlock_only: true).run
      }.not_to(change { user.reload.cards_locked? })
      expect(charge.reload.receipt_due_at).to be_within(2.seconds).of(10.days.ago + 7.days)
    end
  end

  it "is a no-op in unlock_only mode when the card is already unlocked" do
    allow(user).to receive(:card_locking_has_overdue_charge?).and_return(false)
    expect { described_class.new(user:, unlock_only: true).run }.not_to(change { user.reload.cards_locked? })
  end

  it "respects an active admin suppression (does not lock)" do
    allow(user).to receive(:card_locking_suppressed?).and_return(true)
    allow(user).to receive(:card_locking_has_overdue_charge?).and_return(true)
    expect { described_class.new(user:).run }.not_to(change { user.reload.cards_locked? })
  end

  # A suppression unlock is temporary and the receipts are still overdue, so the
  # notification has to carry the expiry rather than the plain "cards work again".
  it "tells a cardholder unlocked by suppression when the exception ends" do
    user.update!(cards_locked: true, card_locking_suppressed_until: 24.hours.from_now)
    allow(user).to receive(:card_locking_has_overdue_charge?).and_return(true)
    allow(user).to receive(:card_locking_overdue_charges).and_return(Ledger::Item.none)

    expect {
      described_class.new(user:).run
    }.to change { user.reload.cards_locked? }.from(true).to(false)
     .and have_enqueued_mail(CardLockingMailer, :cards_unlocked)
     .with(a_hash_including(suppressed_until: be_present))
  end

  it "does not lock an overdue cardholder when the feature is disabled" do
    Flipper.disable(:card_locking)
    allow(user).to receive(:card_locking_has_overdue_charge?).and_return(true)
    expect { described_class.new(user:).run }.not_to(change { user.reload.cards_locked? })
  end

  # The kill switch releases locked cardholders rather than freezing them. Were it
  # an early return, switching the feature off would leave them locked with no way
  # to unlock by uploading.
  it "unlocks an already-locked cardholder when the feature is disabled" do
    user.update!(cards_locked: true)
    Flipper.disable(:card_locking)
    allow(user).to receive(:card_locking_has_overdue_charge?).and_return(true)

    expect {
      described_class.new(user:).run
    }.to change { user.reload.cards_locked? }.from(true).to(false)
     .and have_enqueued_mail(CardLockingMailer, :cards_unlocked)
  end

  describe "activity" do
    let(:system_user) { create(:user, email: User::SYSTEM_USER_EMAIL) }
    let(:admin) { create(:user, :make_admin) }

    before do
      allow(User).to receive(:system_user).and_return(system_user)
      allow(user).to receive(:card_locking_overdue_charges).and_return(Ledger::Item.none)
    end

    def activities(key)
      PublicActivity::Activity.where(recipient: user, key:)
    end

    # Only the lock rows: User's own `tracked` :update callback goes through
    # create_activity too.
    def fail_logging
      allow(user).to receive(:create_activity).and_call_original
      allow(user).to receive(:create_activity).with(a_hash_including(key: start_with("user.cards_"))).and_raise("boom")
    end

    def run(**)
      PublicActivity.with_tracking { described_class.new(user:, **).run }
    end

    it "logs one lock, owned by HCB with no org, however often it runs" do
      allow(user).to receive(:card_locking_has_overdue_charge?).and_return(true)
      overdue = instance_double(ActiveRecord::Relation)
      allow(overdue).to receive(:count).and_return(3)
      allow(user).to receive(:card_locking_overdue_charges).and_return(overdue)

      run
      run

      activity = activities("user.cards_locked").sole
      expect(activity.owner).to eq(system_user)
      expect(activity.event_id).to be_nil
      expect(activity.parameters).to eq(overdue_count: 3)
    end

    it "logs nothing when the lock doesn't change" do
      allow(user).to receive(:card_locking_has_overdue_charge?).and_return(false)

      expect { run }.not_to(change { PublicActivity::Activity.where(key: ["user.cards_locked", "user.cards_unlocked"]).count })
    end

    it "logs nothing when an upload leaves charges overdue" do
      user.update!(cards_locked: true)
      allow(user).to receive(:card_locking_has_overdue_charge?).and_return(true)

      run(unlock_only: true)

      expect(activities("user.cards_unlocked")).to be_empty
    end

    it "logs an unlock for cleared receipts, credited to HCB rather than the uploader" do
      user.update!(cards_locked: true)
      allow(user).to receive(:card_locking_has_overdue_charge?).and_return(false)

      run(unlock_only: true)

      activity = activities("user.cards_unlocked").sole
      expect(activity.owner).to eq(system_user)
      expect(activity.event_id).to be_nil
      expect(activity.parameters).to eq(reason: "receipts", suppressed_until: nil)
    end

    it "credits a suppression unlock to the admin, with its expiry" do
      suppressed_until = 24.hours.from_now.change(usec: 0)
      user.update!(cards_locked: true, card_locking_suppressed_until: suppressed_until)
      allow(user).to receive(:card_locking_has_overdue_charge?).and_return(true)

      run(actor: admin)

      activity = activities("user.cards_unlocked").sole
      expect(activity.owner).to eq(admin)
      expect(activity.parameters).to eq(reason: "suppressed", suppressed_until: suppressed_until.iso8601)
    end

    it "logs a lock owned by HCB when an admin clears a suppression with receipts overdue" do
      allow(user).to receive(:card_locking_has_overdue_charge?).and_return(true)

      run(actor: admin)

      expect(activities("user.cards_locked").sole.owner).to eq(system_user)
    end

    it "says the feature was disabled rather than that receipts cleared" do
      user.update!(cards_locked: true)
      Flipper.disable(:card_locking)
      allow(user).to receive(:card_locking_has_overdue_charge?).and_return(true)

      run(actor: admin)

      activity = activities("user.cards_unlocked").sole
      expect(activity.owner).to eq(system_user)
      expect(activity.parameters[:reason]).to eq("disabled")
    end

    it "still locks and notifies when logging fails" do
      allow(user).to receive(:card_locking_has_overdue_charge?).and_return(true)
      fail_logging

      expect {
        run
      }.to change { user.reload.cards_locked? }.from(false).to(true)
       .and have_enqueued_mail(CardLockingMailer, :cards_locked)
       .and have_enqueued_job(User::SendSmsJob)
    end

    it "still unlocks and notifies when logging fails" do
      user.update!(cards_locked: true)
      allow(user).to receive(:card_locking_has_overdue_charge?).and_return(false)
      fail_logging

      expect {
        run
      }.to change { user.reload.cards_locked? }.from(true).to(false)
       .and have_enqueued_mail(CardLockingMailer, :cards_unlocked)
    end

    it "sends no Discord notification" do
      allow(user).to receive(:card_locking_has_overdue_charge?).and_return(true)

      expect { run }.not_to have_enqueued_job(Discord::ProcessNotificationJob)
    end
  end
end
