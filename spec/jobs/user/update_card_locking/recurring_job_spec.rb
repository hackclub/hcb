# frozen_string_literal: true

require "rails_helper"
require "active_job/continuation/test_helper"

RSpec.describe User::UpdateCardLocking::RecurringJob, type: :job do
  include ActiveJob::Continuation::TestHelper

  let_it_be(:first_user) { create(:user) }
  let_it_be(:second_user) { create(:user) }

  let(:notified_users) { [] }

  before do
    allow(User).to receive(:card_locking_candidates).and_return(User.where(id: [first_user.id, second_user.id]))

    allow(UserService::SendCardLockingNotification).to receive(:new) do |user:|
      instance_double(UserService::SendCardLockingNotification, run: notified_users << user)
    end
  end

  def stub_update_card_locking(raising_for: nil)
    allow(UserService::UpdateCardLocking).to receive(:new) do |user:|
      instance_double(UserService::UpdateCardLocking).tap do |service|
        if user.id == raising_for&.id
          allow(service).to receive(:run).and_raise("Twilio is down")
        else
          allow(service).to receive(:run)
        end
      end
    end
  end

  it "evaluates locking and notifications for every candidate user" do
    stub_update_card_locking

    described_class.perform_now

    expect(notified_users.map(&:id)).to contain_exactly(first_user.id, second_user.id)
  end

  it "refreshes deadlines, updates locking, and notifies each candidate" do
    allow(User).to receive(:card_locking_candidates).and_return(User.where(id: [first_user.id, second_user.id]))
    [UserService::RefreshReceiptDeadlines, UserService::UpdateCardLocking, UserService::SendCardLockingNotification].each do |svc|
      spy = instance_double(svc.name, run: nil)
      allow(svc).to receive(:new).and_return(spy)
      expect(spy).to receive(:run).twice
    end

    described_class.perform_now
  end

  it "reports and moves on when one user raises, rather than starving the rest of the batch" do
    stub_update_card_locking(raising_for: first_user)
    allow(Rails.error).to receive(:report)

    described_class.perform_now

    expect(Rails.error).to have_received(:report).with(instance_of(RuntimeError), context: { user_id: first_user.id })
    expect(notified_users.map(&:id)).to eq([second_user.id])
  end

  it "fails the run when more users fail than the tolerance allows" do
    users = create_list(:user, described_class::FAILURE_TOLERANCE + 1)
    allow(User).to receive(:card_locking_candidates).and_return(User.where(id: users.map(&:id)))
    allow(UserService::UpdateCardLocking).to receive(:new).and_raise("Twilio is down")
    allow(Rails.error).to receive(:report)

    expect { described_class.perform_now }.to raise_error(/Card locking failed for/)
  end

  context "when interrupted mid-sweep" do
    it "resumes after the last finished user instead of starting over" do
      stub_update_card_locking
      described_class.perform_later

      interrupt_job_during_step(described_class, :sweep, cursor: [first_user.id + 1, 1, 0]) { perform_enqueued_jobs }

      expect(notified_users.map(&:id)).to eq([first_user.id])

      perform_enqueued_jobs

      expect(notified_users.map(&:id)).to eq([first_user.id, second_user.id])
    end

    it "counts failures from before the interruption toward the tolerance" do
      users = create_list(:user, described_class::FAILURE_TOLERANCE + 1)
      allow(User).to receive(:card_locking_candidates).and_return(User.where(id: users.map(&:id)))
      allow(UserService::UpdateCardLocking).to receive(:new).and_raise("Twilio is down")
      allow(Rails.error).to receive(:report)
      described_class.perform_later

      interrupt_job_during_step(described_class, :sweep, cursor: [users[5].id + 1, 6, 6]) { perform_enqueued_jobs }

      expect { perform_enqueued_jobs }.to raise_error(/Card locking failed for 11 of 11 users/)
    end
  end
end
