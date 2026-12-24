# frozen_string_literal: true

require "rails_helper"

RSpec.describe GSuiteAccountMailer do
  include ActiveJob::TestHelper

  let(:g_suite_account) { create(:g_suite_account, initial_password: "temporary-pass") }

  before do
    g_suite_account
    clear_enqueued_jobs # creating the organization sends invites
  end

  it "drops the email if the account was deleted before it was sent" do
    described_class.with(g_suite_account:).notify_user_of_reset.deliver_later
    g_suite_account.destroy!

    expect { perform_enqueued_jobs }.not_to(change { ActionMailer::Base.deliveries.size })
  end

  it "still raises when the account can't be loaded for another reason, so the job is retried" do
    described_class.with(g_suite_account:).notify_user_of_reset.deliver_later
    allow(GlobalID::Locator).to receive(:locate).and_raise(ActiveRecord::ConnectionNotEstablished)

    expect { perform_enqueued_jobs }.to raise_error(ActiveJob::DeserializationError)
  end

  describe "emails enqueued before the mailer took a g_suite_account" do
    let(:legacy_details) { { recipient: "backup@example.com", address: "jane@example.org", password: "legacy-pass", event: "Jane's Club" } }

    it "sends the activation email" do
      perform_enqueued_jobs { described_class.notify_user_of_activation(legacy_details).deliver_later }

      mail = ActionMailer::Base.deliveries.last
      expect(mail.to).to eq(["backup@example.com"])
      expect(mail.body.encoded).to include("Jane's Club", "jane@example.org", "legacy-pass")
    end

    it "sends the reset email" do
      perform_enqueued_jobs { described_class.notify_user_of_reset(legacy_details.except(:event)).deliver_later }

      mail = ActionMailer::Base.deliveries.last
      expect(mail.to).to eq(["backup@example.com"])
      expect(mail.body.encoded).to include("jane@example.org", "legacy-pass")
    end
  end
end
