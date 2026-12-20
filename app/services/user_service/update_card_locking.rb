# frozen_string_literal: true

module UserService
  class UpdateCardLocking
    # actor: the admin who triggered this run by suppressing or clearing a
    # suppression, credited on the activity it logs. Nil for the sweep, an
    # authorization or a receipt upload, which are logged as HCB.
    def initialize(user:, unlock_only: false, notify_progress: false, actor: nil)
      @user = user
      @unlock_only = unlock_only
      @notify_progress = notify_progress
      @actor = actor
    end

    def run
      return unless @user.present?
      return if @unlock_only && !@user.cards_locked?

      now = Time.current

      # An unlock is decided on the cardholder's persisted deadlines, so bring
      # them up to date first: a charge that has not been materialized yet (its
      # settlement job still queued, or every charge right after deadlines moved
      # onto ledger items) has no deadline and so looks on time, and unlocking on
      # that would mail "your cards work again" with receipts still overdue.
      RefreshReceiptDeadlines.new(user: @user, now:).run if @unlock_only

      # The kill switch unlocks rather than freezes: as an early return it would
      # strand already-locked cardholders with no way to unlock by uploading, so
      # switching the feature off during an incident would deepen it. Folded into
      # should_lock, disabling it releases them on the next sweep, which reaches
      # every locked cardholder via User.card_locking_candidates.
      should_lock = CardLocking.enabled? && @user.cards_should_lock?(now:)

      # Uploading a receipt can only ever unlock. If a charge is still overdue,
      # leave the lock exactly as it is (do NOT unlock with work outstanding), but
      # tell a cardholder who just uploaded that it landed and more remain, so the
      # "upload to unlock" promise does not appear to have done nothing.
      if @unlock_only && should_lock
        notify_still_locked(now:) if @notify_progress && @user.cards_locked?
        return
      end

      # Enforcement is staged per cardholder by CardLocking.enforcement_start_date:
      # a charge only gets a deadline (and can be overdue here) once its cardholder
      # is in a rollout stage. So should_lock is already false for anyone not yet
      # enrolled; no separate dry-run gate is needed.

      # Row-locked compare-and-set: only writes on an actual transition, and
      # cannot clobber a concurrent unlock because cards_locked is re-read under
      # the lock. Unlike update_all, save! runs callbacks and records a
      # PaperTrail version, preserving the who/when audit trail for the lock
      # state change.
      #
      # NOTE: we cannot use `with_lock`/`lock!` here. `User#lock!` is overridden
      # to lock the *account* (sets locked_at, signs out sessions, revokes API
      # tokens), so `reload(lock: true)` takes the row lock (SELECT ... FOR
      # UPDATE) without triggering that.
      #
      # save!(validate: false) is deliberate: the lock write must not be coupled
      # to unrelated User validations (a legacy-invalid email/phone would
      # otherwise raise and leave a card stuck locked after a valid upload).
      # after_update and PaperTrail hook on save, not validation, so the audit
      # trail is still recorded.
      transitioned = false
      User.transaction do
        @user.reload(lock: true)
        unless @user.cards_locked == should_lock
          @user.cards_locked = should_lock
          @user.save!(validate: false)
          transitioned = true
        end
      end
      return unless transitioned

      # Log and notify outside the row lock, gated on the transition: the sweep
      # and every approved charge run this, so anything ungated would repeat.
      record_lock_activity(locked: should_lock, now:)
      should_lock ? notify_locked(now:) : notify_unlocked(now:)
    end

    private

    # The lock is per cardholder and spans every org they're in, so the row has
    # no event_id: it shows in their own feed (and to auditors) rather than to
    # every teammate, and sends no org Discord notification. Swallows errors so a
    # logging failure can never undo or hold up the lock, or its notifications.
    def record_lock_activity(locked:, now:)
      return unless @user.public_activity_enabled?

      Rails.error.handle do
        if locked
          overdue_count = @user.card_locking_overdue_charges(now:).count("ledger_items.id")
          @user.create_activity(key: "user.cards_locked", owner: User.system_user, recipient: @user, parameters: { overdue_count: })
        else
          reason = unlock_reason(now:)
          suppressed_until = @user.card_locking_suppressed_until&.iso8601 if reason == "suppressed"
          # A receipt-triggered unlock isn't credited: the job doesn't know who
          # uploaded it, and it may have been a teammate.
          owner = (@actor if reason == "suppressed") || User.system_user
          @user.create_activity(key: "user.cards_unlocked", owner:, recipient: @user, parameters: { reason:, suppressed_until: })
        end
      end
    end

    def unlock_reason(now:)
      return "disabled" unless CardLocking.enabled?
      return "suppressed" if @user.card_locking_suppressed?(now:)

      "receipts"
    end

    def notify_locked(now:)
      CardLockingMailer.cards_locked(user: @user).deliver_later
      send_sms(locked_message(now:))
    end

    # An unlock has two very different causes. Clearing your receipts earns the
    # plain "your cards work again". An admin suppression does not: the receipts
    # are still overdue and the cards lock again when it expires, so telling that
    # cardholder their cards work again full stop would be a promise HCB breaks on
    # a date they were never told.
    def notify_unlocked(now:)
      suppressed_until = @user.card_locking_suppressed_until if @user.card_locking_suppressed?(now:)

      CardLockingMailer.cards_unlocked(user: @user, suppressed_until:).deliver_later
      send_sms(unlocked_message(suppressed_until, now:))
    end

    def unlocked_message(suppressed_until, now:)
      return "Your HCB cards work again. Keep uploading receipts within 7 days of the charge, or your cards will lock again. Manage receipts at #{CardLocking.inbox_url}." if suppressed_until.nil?

      count = @user.card_locking_overdue_charges(now:).count("ledger_items.id")
      noun = "receipt".pluralize(count)
      deadline = CardLocking.format_deadline(suppressed_until, @user.assumed_timezone)
      "Your HCB cards work again until #{deadline}, as a one time exception from the HCB team. Upload your #{count} overdue #{noun} before then or your cards lock again. #{CardLocking.inbox_url}"
    end

    def locked_message(now:)
      count = @user.card_locking_overdue_charges(now:).count("ledger_items.id")
      noun = "receipt".pluralize(count)
      verb = count == 1 ? "is" : "are"
      "Your HCB cards are locked because #{count} #{noun} #{verb} overdue. Recurring charges will also fail until you upload. Upload to unlock in seconds at #{CardLocking.inbox_url}."
    end

    # A receipt landed for a still-locked cardholder (uploaded by them or a
    # teammate on their behalf) but overdue charges remain. Confirm the progress to
    # the cardholder so the upload does not look like it did nothing. SMS only, and
    # deduped so a burst of uploads does not spam.
    def notify_still_locked(now:)
      key = "card_locking_still_locked:#{@user.id}"
      return unless Rails.cache.write(key, true, expires_in: 10.minutes, unless_exist: true)

      count = @user.card_locking_overdue_charges(now:).count("ledger_items.id")
      return if count.zero?

      noun = "receipt".pluralize(count)
      verb = count == 1 ? "is" : "are"
      pronoun = count == 1 ? "it" : "them"
      send_sms("Thanks, that receipt is in. #{count} #{noun} #{verb} still overdue. Upload #{pronoun} to unlock your cards at #{CardLocking.inbox_url}.")
    end

    def send_sms(body)
      User::SendSmsJob.perform_later(user_id: @user.id, body:)
    end

  end
end
