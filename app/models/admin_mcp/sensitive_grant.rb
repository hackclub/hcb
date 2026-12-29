# frozen_string_literal: true

# == Schema Information
#
# Table name: admin_mcp_sensitive_grants
#
#  id            :bigint           not null, primary key
#  expires_at    :datetime         not null
#  fields        :jsonb            not null
#  created_at    :datetime         not null
#  updated_at    :datetime         not null
#  approver_id   :bigint           not null
#  connection_id :bigint           not null
#  record_id     :bigint           not null
#  record_type   :string           not null
#  request_id    :bigint           not null
#
# Indexes
#
#  index_admin_mcp_sensitive_grants_lookup            (connection_id,record_type,record_id)
#  index_admin_mcp_sensitive_grants_on_approver_id    (approver_id)
#  index_admin_mcp_sensitive_grants_on_connection_id  (connection_id)
#  index_admin_mcp_sensitive_grants_on_request_id     (request_id)
#
# Foreign Keys
#
#  fk_rails_...  (approver_id => users.id)
#  fk_rails_...  (connection_id => admin_mcp_connections.id)
#  fk_rails_...  (request_id => admin_mcp_requests.id)
#
module AdminMcp
  class SensitiveGrant < ApplicationRecord
    DEFAULT_DURATION = 15.minutes

    belongs_to :request, class_name: "AdminMcp::Request"
    belongs_to :connection, class_name: "AdminMcp::Connection"
    belongs_to :approver, class_name: "User"

    validates :record_type, :record_id, :expires_at, presence: true

    scope :active, -> { where("expires_at > ?", Time.current) }

    def self.active_fields_for(connection:, record:)
      return [] unless connection && record

      active
        .where(connection:, record_type: record.class.name, record_id: record.id)
        .pluck(:fields)
        .flatten
        .map(&:to_s)
        .uniq
    end

  end
end
