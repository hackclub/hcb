# frozen_string_literal: true

module AdminMcpSupport
  def connect_agent(user, name: "Claude", **settings)
    User.find_by(id: User::SYSTEM_USER_ID) || create(:user, id: User::SYSTEM_USER_ID)
    application = AdminMcp::OauthApplication.create!(name:)
    AdminMcp::Connection.create!(user:, application:, name:, **settings)
  end

  # A fresh connection each time, as every request gets.
  def reader(connection) = AdminMcp::Reader.new(AdminMcp::Access.new(AdminMcp::Connection.find(connection.id)))
  def query(connection, sql, **) = reader(connection).query(sql, **)
  def values(connection, sql) = query(connection, sql).rows.map(&:first)

  def submit(connection, sql, reason: "Testing", **)
    AdminMcp::Writer.new(AdminMcp::Connection.find(connection.id)).submit(sql:, reason:, **).submission
  end

  def approve(submission, by:, confirmed: submission.actions.ids)
    submission = AdminMcp::Submission.find(submission.id)
    AdminMcp::Runner.new(submission).approve!(by:, digest: AdminMcp::Runner.digest(submission), confirmed:)
    submission.reload
  end

  def fund(event, cents)
    item = create(:ledger_item, amount_cents: cents, memo: "Donation")
    Ledger::Mapping.map_primary!(ledger: event.ledger, ledger_item: item, mapped_by: Ledger::Mapper::SYSTEM)
    item.update_columns(amount_cents: cents, memo: "Donation", ct_count: 1, status: "settled")
    item
  end
end

RSpec.configure { |config| config.include AdminMcpSupport }
