# frozen_string_literal: true

class GSuite
  class VerifyAllJob < ApplicationJob
    queue_as :default
    def perform(workspace_ids = nil)
      workspaces = GSuite.verifying
      workspaces = workspaces.where(id: workspace_ids) if workspace_ids
      workspaces.in_batches(of: 100) do |g_suites|
        g_suites.pluck(:id).each do |g_suite_id|
          GSuiteService::Verify.new(g_suite_id:).run
        end
      end
    end

  end

end
