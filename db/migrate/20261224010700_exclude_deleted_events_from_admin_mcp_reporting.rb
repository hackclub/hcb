# frozen_string_literal: true

class ExcludeDeletedEventsFromAdminMcpReporting < ActiveRecord::Migration[8.1]
  def up
    replace_events_view("WHERE deleted_at IS NULL")
  end

  def down
    replace_events_view("")
  end

  private

  def replace_events_view(predicate)
    safety_assured do
      execute <<~SQL
        CREATE OR REPLACE VIEW admin_mcp_sql.events WITH (security_barrier = true) AS
        SELECT id, name, slug, description, public_message, aasm_state, created_at, updated_at, activated_at, is_public
        FROM public.events
        #{predicate}
      SQL
    end
  end
end
