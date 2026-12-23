# frozen_string_literal: true

# == Schema Information
#
# Table name: admin_mcp_submissions
#
#  id              :bigint           not null, primary key
#  decided_at      :datetime
#  decision_note   :text
#  fingerprint     :string           not null
#  idempotency_key :string           not null
#  reason          :text             not null
#  sql             :text             not null
#  status          :string           not null
#  created_at      :datetime         not null
#  updated_at      :datetime         not null
#  connection_id   :bigint           not null
#  decided_by_id   :bigint
#
# Indexes
#
#  index_admin_mcp_submissions_idempotency                       (connection_id,idempotency_key) UNIQUE
#  index_admin_mcp_submissions_on_connection_id                  (connection_id)
#  index_admin_mcp_submissions_on_connection_id_and_fingerprint  (connection_id,fingerprint)
#  index_admin_mcp_submissions_on_decided_by_id                  (decided_by_id)
#  index_admin_mcp_submissions_on_status                         (status)
#
# Foreign Keys
#
#  fk_rails_...  (connection_id => admin_mcp_connections.id)
#  fk_rails_...  (decided_by_id => users.id)
#
module AdminMcp
  # One call to `submit`: the SQL an agent wrote, the actions HCB read from it,
  # and what a person decided. It's approved or rejected as written (A11).
  class Submission < ApplicationRecord
    has_paper_trail

    belongs_to :connection, class_name: "AdminMcp::Connection", inverse_of: :submissions
    belongs_to :decided_by, class_name: "User", optional: true
    has_many :actions, -> { order(:position) }, class_name: "AdminMcp::Action", inverse_of: :submission

    enum :status, {
      waiting: "waiting",     # for a person to decide
      running: "running",
      finished: "finished",   # everything that was going to run has
      rejected: "rejected",
      canceled: "canceled",
    }

    delegate :user, to: :connection

    def cancel!(note)
      with_lock do
        return false unless waiting?

        update!(status: :canceled, decision_note: note, decided_at: Time.current)
        actions.where(status: "waiting").update_all(status: "canceled", updated_at: Time.current)
      end
      true
    end

    def reject!(by:, note: nil)
      with_lock do
        return false unless waiting?

        update!(status: :rejected, decided_by: by, decided_at: Time.current, decision_note: note.presence)
        actions.where(status: "waiting").update_all(status: "rejected", updated_at: Time.current)
      end
      true
    end

    def url = Rails.application.routes.url_helpers.admin_mcp_submission_url(self)

  end
end
