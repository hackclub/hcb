# frozen_string_literal: true

require "rails_helper"

RSpec.describe Maintenance::BackfillAchRejectionActivityOwnersTask, versioning: true do
  let_it_be(:event) { create(:event) }
  let_it_be(:member) { create(:user) }

  def transfer
    create(:canonical_pending_transaction, amount_cents: 1000, event:, fronted: true)
    create(:ach_transfer, event:)
  end

  # How canceling logged a rejection before #16923: with no owner. Returns the activity.
  def ownerless_rejection(ach_transfer = transfer, whodunnit: member.id.to_s, **controller_info)
    PaperTrail.request(whodunnit:, controller_info:) do
      PublicActivity.with_tracking { ach_transfer.mark_rejected! }
    end
    PublicActivity::Activity.where(trackable: ach_transfer, key: "ach_transfer.rejected").sole
  end

  describe "#collection" do
    it "is the ACH rejections that have no owner" do
      ownerless = ownerless_rejection
      credited = transfer
      PublicActivity.with_tracking { credited.mark_rejected!(create(:user, :make_admin)) }
      canceled = transfer
      PublicActivity.with_tracking { canceled.cancel!(member) }

      expect(described_class.collection).to contain_exactly(ownerless)
    end
  end

  describe "#process" do
    it "credits the cancellation to whoever was signed in, as a cancellation" do
      activity = ownerless_rejection

      expect { described_class.process(activity) }.not_to(change { activity.reload.updated_at })

      expect(activity).to have_attributes(key: "ach_transfer.canceled", owner: member)
      expect(described_class.collection).to be_empty
    end

    it "keeps a rejected payroll payout as a rejection" do
      ach_transfer = transfer
      allow_any_instance_of(AchTransfer).to receive(:employee_payment).and_return(instance_double(Employee::Payment, mark_rejected!: true))
      activity = ownerless_rejection(ach_transfer)

      described_class.process(activity)

      expect(activity.reload).to have_attributes(key: "ach_transfer.rejected", owner: member)
    end

    it "leaves a rejection made while impersonating alone" do
      activity = ownerless_rejection(impersonated_by_id: create(:user, :make_admin).id)

      described_class.process(activity)

      expect(activity.reload).to have_attributes(key: "ach_transfer.rejected", owner: nil)
    end

    it "leaves a rejection made off the site alone" do
      from_a_job = ownerless_rejection(whodunnit: nil)
      from_the_console = ownerless_rejection(whodunnit: "Ada Admin")

      [from_a_job, from_the_console].each { |activity| described_class.process(activity) }

      expect([from_a_job, from_the_console].map(&:reload)).to all(have_attributes(key: "ach_transfer.rejected", owner: nil))
    end

    it "leaves a rejection by a user who no longer exists alone" do
      activity = ownerless_rejection(whodunnit: "0")

      described_class.process(activity)

      expect(activity.reload).to have_attributes(key: "ach_transfer.rejected", owner: nil)
    end
  end
end
