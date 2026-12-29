# frozen_string_literal: true

module Maintenance
  # Credits ownerless "rejected an ACH transfer" activities to whoever
  # rejected the transfer, so the feed names them instead of "A user".
  #
  # Until #16923, canceling an ACH transfer logged `ach_transfer.rejected`
  # with no owner. The transfer's PaperTrail version that moved it to
  # `rejected` still records who was signed in, so the owner comes from there.
  #
  # Staff rejecting a transfer from the admin queue has always passed an
  # owner, so an ownerless rejection made on the site was the cancel button
  # and becomes `ach_transfer.canceled`. The exception is a payroll or
  # payment payout: rejecting its payment rejects the transfer with no owner
  # too, so those keep their key and only gain an owner.
  #
  # Left alone, and so still in the collection after a run:
  # - rejections made off the site (jobs, console), whose version has no user
  #   id to credit
  # - rejections made while impersonating, whose version names the
  #   impersonated user rather than the staff member acting
  #
  # To see how many it will credit, before running (in Blazer, say):
  #
  #   SELECT COUNT(*) AS ownerless,
  #          COUNT(*) FILTER (WHERE v.whodunnit ~ '^[0-9]+$' AND v.impersonated_by_id IS NULL) AS creditable
  #   FROM activities a
  #   LEFT JOIN LATERAL (
  #     SELECT whodunnit, impersonated_by_id FROM versions
  #     WHERE item_type = 'AchTransfer' AND item_id = a.trackable_id
  #       AND object_changes -> 'aasm_state' ->> 1 = 'rejected'
  #     ORDER BY id DESC LIMIT 1
  #   ) v ON true
  #   WHERE a.key = 'ach_transfer.rejected' AND a.owner_id IS NULL AND a.trackable_type = 'AchTransfer'
  #
  # Afterwards `creditable` should be 0, bar users who have since been deleted.
  class BackfillAchRejectionActivityOwnersTask < MaintenanceTasks::Task
    def collection
      PublicActivity::Activity.where(key: "ach_transfer.rejected", owner_id: nil, trackable_type: "AchTransfer")
    end

    def process(activity)
      transfer = activity.trackable
      return if transfer.nil?

      rejection = transfer.versions.where_object_changes_to(aasm_state: "rejected").last
      return if rejection.nil? || rejection.impersonated_by_id.present?
      # The console records a typed name here, not a user id.
      return unless rejection.whodunnit.to_s.match?(/\A\d+\z/)

      user = User.find_by(id: rejection.whodunnit)
      return if user.nil?

      canceled = transfer.payment_attempt.nil? && transfer.employee_payment.nil?

      # `update_columns` leaves `updated_at` alone; nothing happened to the activity today.
      activity.update_columns(owner_type: "User", owner_id: user.id, key: canceled ? "ach_transfer.canceled" : "ach_transfer.rejected")
    end

  end
end
