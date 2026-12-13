# frozen_string_literal: true

# `allow_reimbursement_report` was added defaulting to false, but events that
# already permit reimbursement conversions were effectively offering
# reimbursements already, so they'd silently lose the option. New settings
# mirror `reimbursement_conversions_enabled` on create; existing ones need this.
class BackfillAllowReimbursementReportOnCardGrantSettings < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  class MigrationCardGrantSetting < ActiveRecord::Base
    self.table_name = "card_grant_settings"

  end

  def up
    MigrationCardGrantSetting
      .where(allow_reimbursement_report: false, reimbursement_conversions_enabled: true)
      .in_batches(of: 1000) do |relation|
        relation.update_all(allow_reimbursement_report: true)
      end
  end

  def down
    # No-op: we can't tell backfilled rows apart from ones set by an organizer.
  end

end
