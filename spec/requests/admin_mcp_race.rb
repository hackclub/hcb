# frozen_string_literal: true

require "rails_helper"

# Run explicitly against a disposable database. Real row locks require independent
# transactions, so this test intentionally commits fixtures across connections.
RSpec.describe "Admin MCP simultaneous retries", type: :request do
  self.use_transactional_tests = false

  before do
    raise "Use a dedicated hcb_plan_retry_<number>_test database" unless ActiveRecord::Base.connection.current_database.match?(/\Ahcb_plan_retry_\d+_test\z/)
  end

  def race(&work)
    ready = Queue.new
    start = Queue.new
    workers = Array.new(2) do
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          ready << true
          start.pop
          work.call
        end
      end
    end
    2.times { ready.pop(timeout: 10) || raise("Workers failed to start") }
    2.times { start << true }
    workers.map(&:value)
  ensure
    2.times { start << true }
    workers&.each(&:join)
  end

  it "creates one request and one transfer under concurrent retries and double approval" do
    admin = create(:user, :admin)
    token = create(:api_token, user: admin, scopes: "mcp:admin")
    connection = AdminMcp::Connection.find_or_create_for_token!(user: admin, token:)
    source = create(:event)
    destination = create(:event)
    params = { source_event_id: source.id, destination_event_id: destination.id, amount_cents: 5000, name: "Retry check" }
    results = race do
      context = AdminMcpService::Context.new(user: User.find(admin.id), token: ApiToken.find(token.id))
      AdminMcpService::PlanExecutor.new(context:).execute(
        steps: [{ op: "action", action: "create_disbursement", params: }], reason: "Retry check"
      )
    end
    expect(results.pluck(:request_uid).uniq.size).to eq(1)
    expect(results.pluck(:idempotent_replay)).to contain_exactly(true, false)
    expect(connection.requests.count).to eq(1)
    outcomes = race do
      item = AdminMcp::Request.find_by!(request_uid: results.first[:request_uid])
      AdminMcpService::ActionExecutor.new.execute_request!(item, approver: User.find(admin.id))
      item.status
    rescue AdminMcpService::Errors::InvalidPlan
      "already handled"
    end
    expect(outcomes).to contain_exactly("completed", "already handled")
    expect(Disbursement.where(source_event: source, destination_event: destination, amount: 5000).count).to eq(1)
  end
end
