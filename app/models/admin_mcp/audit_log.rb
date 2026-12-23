# frozen_string_literal: true

# == Schema Information
#
# Table name: admin_mcp_audit_logs
#
#  id                  :bigint           not null, primary key
#  action_name         :string           not null
#  after_state         :jsonb            not null
#  agent_reason        :text
#  before_state        :jsonb            not null
#  metadata            :jsonb            not null
#  needed_approval     :boolean          default(FALSE), not null
#  reversible          :boolean          default(FALSE), not null
#  undone_at           :datetime
#  created_at          :datetime         not null
#  updated_at          :datetime         not null
#  approval_item_id    :bigint
#  approved_by_user_id :bigint
#  connection_id       :bigint           not null
#  target_id           :bigint
#  target_type         :string
#  undone_by_user_id   :bigint
#  user_id             :bigint           not null
#
# Indexes
#
#  index_admin_mcp_audit_logs_on_approval_item_id     (approval_item_id)
#  index_admin_mcp_audit_logs_on_approved_by_user_id  (approved_by_user_id)
#  index_admin_mcp_audit_logs_on_connection_id        (connection_id)
#  index_admin_mcp_audit_logs_on_undone_by_user_id    (undone_by_user_id)
#  index_admin_mcp_audit_logs_on_user_id              (user_id)
#
# Foreign Keys
#
#  fk_rails_...  (approval_item_id => admin_mcp_approval_items.id)
#  fk_rails_...  (approved_by_user_id => users.id)
#  fk_rails_...  (connection_id => admin_mcp_connections.id)
#  fk_rails_...  (undone_by_user_id => users.id)
#  fk_rails_...  (user_id => users.id)
#
module AdminMcp
  class AuditLog < ApplicationRecord
    belongs_to :connection, inverse_of: :audit_logs
    belongs_to :user
    belongs_to :approved_by_user, class_name: "User", optional: true
    belongs_to :approval_item, optional: true
    belongs_to :undone_by_user, class_name: "User", optional: true

    validates :action_name, presence: true

  end
end
