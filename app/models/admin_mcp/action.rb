# frozen_string_literal: true

# == Schema Information
#
# Table name: admin_mcp_actions
#
#  id               :bigint           not null, primary key
#  atomic_group     :integer
#  changes_made     :jsonb            not null
#  depends_on       :jsonb            not null
#  error            :text
#  kind             :string           not null
#  label            :string
#  needs_approval   :boolean          not null
#  params           :jsonb            not null
#  position         :integer          not null
#  ran_at           :datetime
#  result           :jsonb            not null
#  shown            :jsonb            not null
#  state_at_request :jsonb            not null
#  status           :string           not null
#  undone_at        :datetime
#  created_at       :datetime         not null
#  updated_at       :datetime         not null
#  approved_by_id   :bigint
#  record_id        :bigint
#  record_type      :string
#  submission_id    :bigint           not null
#  undone_by_id     :bigint
#
# Indexes
#
#  index_admin_mcp_actions_on_approved_by_id              (approved_by_id)
#  index_admin_mcp_actions_on_record_type_and_record_id   (record_type,record_id)
#  index_admin_mcp_actions_on_submission_id               (submission_id)
#  index_admin_mcp_actions_on_submission_id_and_position  (submission_id,position) UNIQUE
#  index_admin_mcp_actions_on_undone_by_id                (undone_by_id)
#
# Foreign Keys
#
#  fk_rails_...  (approved_by_id => users.id)
#  fk_rails_...  (submission_id => admin_mcp_submissions.id)
#  fk_rails_...  (undone_by_id => users.id)
#
module AdminMcp
  # One thing an agent asked HCB to do, and the record of it being done (A13).
  # AdminMcp::Actions has what each kind means.
  class Action < ApplicationRecord
    has_paper_trail

    belongs_to :submission, class_name: "AdminMcp::Submission", inverse_of: :actions
    belongs_to :approved_by, class_name: "User", optional: true
    belongs_to :undone_by, class_name: "User", optional: true
    belongs_to :record, polymorphic: true, optional: true

    delegate :connection, to: :submission

    enum :status, {
      waiting: "waiting",
      running: "running", # left here only if HCB died midway. Never retried on its own.
      done: "done",
      failed: "failed",
      not_run: "not_run", # something it depends on failed
      rejected: "rejected",
      canceled: "canceled",
    }

    scope :unattended, -> { done.where(needs_approval: false) }

    def handler = @handler ||= AdminMcp::Actions.fetch(kind).new(self)
    # A handler remembers the records and balances it read. Running needs them
    # as they are now, after any earlier steps.
    def fresh_handler = @handler = AdminMcp::Actions.fetch(kind).new(self)

    def undoable? = done? && undone_at.nil? && handler.reversible?

    def undo!(by:)
      with_lock do
        raise ArgumentError, "This can't be undone" unless undoable?

        handler.undo!(by)
        update!(undone_at: Time.current, undone_by: by)
      end
    end

  end
end
