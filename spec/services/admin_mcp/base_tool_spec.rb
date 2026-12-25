# frozen_string_literal: true

require "rails_helper"

RSpec.describe AdminMcp::BaseTool do
  it "logs a redacted call and returns a JSON error without leaking exception details" do
    user = create(:user)
    connection, raw_token = AdminMcp::Connection.generate_for(user:, name: "Test agent")
    server_context = { admin_mcp: AdminMcp::Context.new(connection:) }
    arguments = { intent: "Check #{raw_token}", nested: [{ secret: "test value" }] }

    response = AdminMcp::Server::Whoami.execute_with_logging(server_context:, arguments:) do
      raise Authz::Forbidden, "Do not expose #{raw_token}"
    end

    expect(response).to be_error
    expect(JSON.parse(response.content.sole.fetch(:text))).to eq("error" => "not_authorized")
    expect(connection.tool_call_logs.sole).to have_attributes(
      status: "error", error_code: "not_authorized", intent: "Check [REDACTED]",
      arguments_redacted: { "intent" => "Check [REDACTED]", "nested" => [{ "secret" => "[REDACTED]" }] }
    )
  end
end
