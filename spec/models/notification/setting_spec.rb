# frozen_string_literal: true

require "rails_helper"

RSpec.describe Notification::Setting do
  let(:user) { create(:user) }
  let(:event) { create(:event) }

  def join(event, user: self.user, **attrs)
    create(:organizer_position, user:, event:, **attrs)
  end

  def defaults = described_class.find_by(user:, event: nil)

  def override = described_class.find_by(user:, event:)

  describe "validations" do
    it "accepts known frequencies only" do
      expect(described_class.new(user:, config: { "donation.received" => "off" })).to be_valid
      expect(described_class.new(user:, config: { "donation.received" => "sometimes" })).not_to be_valid
      expect(described_class.new(user:, config: { "donation.received" => true })).not_to be_valid
      expect(described_class.new(user:, config: "off")).not_to be_valid
    end

    it "leaves settings for types it doesn't know alone" do
      setting = described_class.create!(user:, config: { "from_another.release" => "weekly" })
      setting.choose("donation.received" => "off")
      setting.save!

      expect(setting.reload.config).to eq("from_another.release" => "weekly", "donation.received" => "off")
    end

    it "only lets someone customize an organization they're on the team of" do
      setting = described_class.new(user:, event:)
      expect(setting).not_to be_valid
      expect(setting.errors[:event]).to be_present

      join(event)
      expect(described_class.new(user:, event:)).to be_valid
    end

    it "allows one row of defaults and one row per organization", :aggregate_failures do
      join(event)
      described_class.create!(user:)
      described_class.create!(user:, event:)

      expect { described_class.create!(user:) }.to raise_error(ActiveRecord::RecordNotUnique)
      expect { described_class.create!(user:, event:) }.to raise_error(ActiveRecord::RecordNotUnique)
      expect { described_class.create!(user: create(:user)) }.not_to raise_error
    end
  end

  describe "#chosen_frequency" do
    it "treats anything that isn't a frequency as not chosen" do
      setting = described_class.new(user:, config: { "donation.received" => "off", "invoice.paid" => "bogus", "invoice.sent" => nil })

      expect(setting.chosen_frequency("donation.received")).to eq("off")
      expect(setting.chosen_frequency("invoice.paid")).to be_nil
      expect(setting.chosen_frequency("invoice.sent")).to be_nil
      expect(setting.chosen_frequency("comment.my_threads")).to be_nil
    end
  end

  describe ".choose!" do
    let(:everything_on) { Notification.types.to_h { |type| [type.key, "instant"] } }

    it "stores nothing for settings left at their defaults" do
      described_class.choose!(user:, frequencies: everything_on)

      expect(defaults.config).to eq({})
    end

    it "stores only what changed" do
      described_class.choose!(user:, frequencies: everything_on.merge("donation.received" => "off"))

      expect(defaults.config).to eq("donation.received" => "off")
    end

    it "forgets a setting that is changed back to its default" do
      described_class.choose!(user:, frequencies: { "donation.received" => "off" })
      described_class.choose!(user:, frequencies: { "donation.received" => "instant" })

      expect(defaults.config).to eq({})
    end

    it "doesn't touch types that weren't submitted" do
      described_class.choose!(user:, frequencies: { "donation.received" => "off" })
      described_class.choose!(user:, frequencies: { "invoice.paid" => "off" })

      expect(defaults.config).to eq("donation.received" => "off", "invoice.paid" => "off")
    end

    it "picks up the row a simultaneous first save created, instead of failing on the unique index" do
      described_class.choose!(user:, frequencies: { "donation.received" => "off" })
      # What the save that loses the race sees: no row when it looks, one by the time it inserts
      relation = described_class.lock
      found = false
      allow(relation).to receive(:find_by).and_wrap_original do |find_by, *args|
        next find_by.call(*args) if found

        found = true
        nil
      end
      allow(described_class).to receive(:lock).and_return(relation)

      described_class.choose!(user:, frequencies: { "invoice.paid" => "off" })

      expect(described_class.count).to eq(1)
      expect(defaults.config).to eq("donation.received" => "off", "invoice.paid" => "off")
    end

    it "ignores types that don't exist" do
      described_class.choose!(user:, frequencies: { "nope.nothing" => "off", "donation.received" => "off" })

      expect(defaults.config).to eq("donation.received" => "off")
    end

    it "refuses a frequency that doesn't exist, and saves none of the submission" do
      expect {
        described_class.choose!(user:, frequencies: { "donation.received" => "off", "invoice.paid" => "hourly" })
      }.to raise_error(ActiveRecord::RecordInvalid)

      expect(defaults).to be_nil
    end

    it "replaces a stored value that isn't a frequency instead of tripping over it" do
      described_class.new(user:, config: { "invoice.paid" => "bogus" }).save!(validate: false)

      described_class.choose!(user:, frequencies: { "donation.received" => "off" })

      expect(defaults.config).to eq("donation.received" => "off")
    end

    it "compares against the settings carried over from the old user columns" do
      user.update!(comment_notifications: :my_threads, monthly_donation_summary: false)

      # Exactly what the page shows for them: nothing to store.
      described_class.choose!(user:, frequencies: everything_on.merge("comment.all_threads" => "off", "donation.monthly_summary" => "off"))
      expect(defaults.config).to eq({})

      described_class.choose!(user:, frequencies: { "comment.all_threads" => "instant", "donation.monthly_summary" => "instant" })
      expect(defaults.config).to eq("comment.all_threads" => "instant", "donation.monthly_summary" => "instant")
    end

    it "records who changed what", versioning: true do
      described_class.choose!(user:, frequencies: { "donation.received" => "off" })

      expect(defaults.versions.last.object_changes["config"]).to eq([{}, { "donation.received" => "off" }])
    end

    context "for one organization" do
      before { join(event) }

      it "stores nothing while the organization matches their defaults" do
        described_class.choose!(user:, frequencies: { "donation.received" => "off" })
        described_class.choose!(user:, event:, frequencies: everything_on.merge("donation.received" => "off"))

        expect(override.config).to eq({})
        expect(override).not_to be_customized
      end

      it "pins what differs from their defaults" do
        described_class.choose!(user:, event:, frequencies: everything_on.merge("donation.received" => "off"))

        expect(override.config).to eq("donation.received" => "off")
        expect(override).to be_customized
        expect(override).to be_customized("donation.received")
        expect(override).not_to be_customized("invoice.paid")
        expect(override.customized_count).to eq(1)
        expect(defaults).to be_nil
      end

      it "un-pins a setting changed back to their default" do
        described_class.choose!(user:, event:, frequencies: { "donation.received" => "off" })
        described_class.choose!(user:, event:, frequencies: { "donation.received" => "instant" })

        expect(override.config).to eq({})
      end

      it "can turn on for one organization what is off by default" do
        described_class.choose!(user:, frequencies: { "donation.received" => "off" })
        described_class.choose!(user:, event:, frequencies: { "donation.received" => "instant" })

        expect(override.config).to eq("donation.received" => "instant")
        expect(user.notify?("donation.received", event:)).to be(true)
        expect(user.notify?("donation.received")).to be(false)
      end

      # They said "on for this organization". Saving the organization's page
      # again later, untouched, must not quietly turn that into "whatever my
      # default is": the next change to their default would switch it off.
      it "keeps a pinned setting pinned when their default catches up with it" do
        described_class.choose!(user:, frequencies: { "donation.received" => "off" })
        described_class.choose!(user:, event:, frequencies: { "donation.received" => "instant" })
        described_class.choose!(user:, frequencies: { "donation.received" => "instant" })

        described_class.choose!(user:, event:, frequencies: everything_on)
        expect(override.config).to eq("donation.received" => "instant")

        described_class.choose!(user:, frequencies: { "donation.received" => "off" })
        expect(user.notify?("donation.received", event:)).to be(true)
      end

      it "refuses an organization they aren't on the team of" do
        expect {
          described_class.choose!(user:, event: create(:event), frequencies: { "donation.received" => "off" })
        }.to raise_error(ActiveRecord::RecordInvalid)
      end
    end

    # Two saves at once would otherwise each write back a config without the other's change
    it "locks the row while it works out what changed" do
      described_class.choose!(user:, frequencies: { "donation.received" => "off" })

      queries = []
      subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, payload| queries << payload[:sql] }
      described_class.choose!(user:, frequencies: { "invoice.paid" => "off" })
      ActiveSupport::Notifications.unsubscribe(subscriber)

      expect(queries.grep(/FROM "notification_settings".*FOR UPDATE/)).to be_present
      expect(defaults.config).to eq("donation.received" => "off", "invoice.paid" => "off")
    end

    it "uses the row another request created first" do
      existing = described_class.create!(user:, config: { "invoice.paid" => "off" })
      # The first lookup misses, as it would if the other request committed just after it.
      relation = described_class.lock
      allow(described_class).to receive(:lock).and_return(relation)
      allow(relation).to receive(:find_by).and_return(nil, existing)

      described_class.choose!(user:, frequencies: { "donation.received" => "off" })

      expect(described_class.where(user:).count).to eq(1)
      expect(defaults.config).to eq("invoice.paid" => "off", "donation.received" => "off")
    end
  end

  describe "leaving an organization" do
    it "drops what they chose for it, and nothing else", :aggregate_failures do
      other_event = create(:event)
      teammate = create(:user)
      position = join(event)
      join(other_event)
      join(event, user: teammate)
      described_class.choose!(user:, frequencies: { "invoice.paid" => "off" })
      described_class.choose!(user:, event:, frequencies: { "donation.received" => "off" })
      described_class.choose!(user:, event: other_event, frequencies: { "donation.received" => "off" })
      described_class.choose!(user: teammate, event:, frequencies: { "donation.received" => "off" })

      position.destroy!

      expect(described_class.where(user:, event:)).to be_empty
      expect(described_class.where(user:).pluck(:event_id)).to contain_exactly(nil, other_event.id)
      expect(described_class.where(user: teammate, event:)).to exist

      # So coming back would start from their defaults
      expect(user.notify?("donation.received", event:)).to be(true)
      expect(user.notify?("invoice.paid", event:)).to be(false)
    end
  end
end
