# frozen_string_literal: true

# Redo an agent table's rows when the records they're made from are saved.
# Off unless AGENT_DATABASE_URL is set. See AgentDb::Watcher.
Rails.application.config.to_prepare do
  AgentDb::Watcher.install! if AgentDb.enabled? && !Rails.env.test?
end
