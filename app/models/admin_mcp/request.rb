# frozen_string_literal: true

# == Schema Information
#
# Table name: admin_mcp_requests
#
#  id                :bigint           not null, primary key
#  agent_reason      :text
#  approved_at       :datetime
#  auto_executed     :boolean          default(FALSE), not null
#  canceled_at       :datetime
#  decision_note     :text
#  executed_at       :datetime
#  expires_at        :datetime
#  idempotency_key   :string
#  rejected_at       :datetime
#  request_uid       :string           not null
#  requires_approval :boolean          default(TRUE), not null
#  risk_level        :string           default("low"), not null
#  risk_reasons      :jsonb            not null
#  status            :string           default("pending"), not null
#  steps             :jsonb            not null
#  created_at        :datetime         not null
#  updated_at        :datetime         not null
#  approver_id       :bigint
#  connection_id     :bigint           not null
#  requester_id      :bigint           not null
#
# Indexes
#
#  index_admin_mcp_requests_on_approver_id                 (approver_id)
#  index_admin_mcp_requests_on_connection_and_idempotency  (connection_id,idempotency_key) UNIQUE WHERE (idempotency_key IS NOT NULL)
#  index_admin_mcp_requests_on_connection_id               (connection_id)
#  index_admin_mcp_requests_on_request_uid                 (request_uid) UNIQUE
#  index_admin_mcp_requests_on_requester_id                (requester_id)
#  index_admin_mcp_requests_on_status_and_created_at       (status,created_at)
#
# Foreign Keys
#
#  fk_rails_...  (approver_id => users.id)
#  fk_rails_...  (connection_id => admin_mcp_connections.id)
#  fk_rails_...  (requester_id => users.id)
#
module AdminMcp
  class Request < ApplicationRecord
    STATUSES = %w[pending approved executing completed partially_failed failed rejected canceled undone].freeze
    RISK_LEVELS = %w[low elevated high].freeze
    DEFAULT_TTL = 24.hours

    belongs_to :connection, class_name: "AdminMcp::Connection"
    belongs_to :requester, class_name: "User"
    belongs_to :approver, class_name: "User", optional: true

    has_many :sensitive_grants, class_name: "AdminMcp::SensitiveGrant", dependent: :destroy

    validates :request_uid, presence: true, uniqueness: true
    validates :status, inclusion: { in: STATUSES }
    validates :risk_level, inclusion: { in: RISK_LEVELS }

    before_validation :assign_defaults, on: :create

    scope :pending_review, -> { where(status: "pending").order(created_at: :desc) }
    scope :awaiting_review, -> {
      connections = AdminMcp::Connection.active
      available = connections.where(api_token_id: nil).or(connections.where(api_token_id: ApiToken.accessible.select(:id)))
      where(status: "pending", connection_id: available.select(:id)).where("expires_at IS NULL OR expires_at > ?", Time.current)
    }
    scope :recent, -> { order(created_at: :desc) }

    def to_param
      request_uid
    end

    def pending?
      status == "pending"
    end

    def expired?
      expires_at.present? && expires_at <= Time.current
    end

    def actionable?
      pending? && !expired? && connection.active?
    end

    def high_risk?
      risk_level == "high"
    end

    def elevated_risk?
      risk_level == "elevated"
    end

    def age_seconds
      (Time.current - created_at).to_i
    end

    def undoable?
      status == "completed" &&
        steps.any? { |s| s["status"] == "completed" && s["undo_payload"].present? && s["undone_at"].blank? }
    end

    def summary_title
      actions = steps.map { |s| s["action"] }.uniq
      if steps.size == 1
        actions.first.to_s.humanize.to_s
      else
        "#{steps.size} actions (#{actions.first(3).map(&:humanize).join(', ')}#{actions.size > 3 ? ', ...' : ''})"
      end
    end

    private

    def assign_defaults
      self.request_uid ||= "mcpr_#{SecureRandom.urlsafe_base64(16)}"
      self.expires_at ||= DEFAULT_TTL.from_now if requires_approval?
    end

  end
end
