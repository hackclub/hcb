# frozen_string_literal: true

require "rails_helper"

RSpec.describe OrganizerPosition, type: :model do
  let(:organizer_position) { create(:organizer_position) }

  it "is valid" do
    expect(organizer_position).to be_valid
  end

  context "missing user" do
    before do
      organizer_position.user = nil
    end

    it "is not valid" do
      expect(organizer_position).to_not be_valid
    end
  end

  context "missing event" do
    before do
      organizer_position.event = nil
    end

    it "is not valid" do
      expect(organizer_position).to_not be_valid
    end
  end

  describe ".role_at_least?" do
    let(:event) { create(:event) }
    let(:member) { create(:organizer_position, event:, role: :member).user }

    it "keeps access during the two-factor grace period" do
      require_two_factor_authentication!(event, at: 1.day.ago)

      expect(described_class.role_at_least?(member, event, :member)).to eq(true)
    end

    it "shuts out members who ran out their two-factor grace period" do
      require_two_factor_authentication!(event, at: 8.days.ago)

      expect(described_class.role_at_least?(member, event, :reader)).to eq(false)
      expect(described_class.role_at_least?(member, event, :member)).to eq(false)
    end

    it "keeps access for members who use two-factor authentication" do
      member = create(:organizer_position, event:, role: :member, user: create(:user, :with_two_factor_authentication)).user
      require_two_factor_authentication!(event, at: 8.days.ago)

      expect(described_class.role_at_least?(member, event, :member)).to eq(true)
    end
  end

  describe "demoting to reader" do
    it "freezes their cards, crediting whoever changed the role" do
      manager = create(:user)
      card = create(:stripe_card, :with_stripe_id, event: organizer_position.event, stripe_cardholder: create(:stripe_cardholder, user: organizer_position.user), initially_activated: true)
      allow(StripeService::Issuing::Card).to receive(:update)
      allow_any_instance_of(StripeCard).to receive(:sync_from_stripe!) do |c|
        c.stripe_status = "inactive"
        c
      end

      PublicActivity.with_tracking do
        organizer_position.role_changed_by = manager
        organizer_position.update!(role: :reader)
      end

      expect(card.reload).to be_frozen
      expect(PublicActivity::Activity.where(trackable: card).sole).to have_attributes(key: "stripe_card.frozen", owner: manager)
    end

    it "forgets who changed the role once saved" do
      organizer_position.role_changed_by = create(:user)
      organizer_position.update!(role: :reader)

      expect(organizer_position.role_changed_by).to be_nil
    end
  end

  describe "reimbursement reviewer opt-ins" do
    it "follow the manager role" do
      position = create(:organizer_position, role: :member)

      expect(position.reimbursement_reviewer_opt_ins).to be_empty

      position.update!(role: :manager)

      expect(position.reimbursement_reviewer_opt_ins.reload.map(&:event)).to eq([position.event])

      position.update!(role: :member)

      expect(position.reimbursement_reviewer_opt_ins.reload).to be_empty
    end

    it "are removed along with the position" do
      position = create(:organizer_position, role: :manager)
      opt_in = position.reimbursement_reviewer_opt_ins.sole

      position.destroy!

      expect(position.reload).to be_deleted
      expect(Event::ReimbursementReviewer::OptIn.exists?(opt_in.id)).to be(false)
    end
  end

  describe "#removed_by", versioning: true do
    let(:position) { create(:organizer_position) }
    let(:remover) { create(:user) }

    it "is the user whose request soft deleted the position" do
      PaperTrail.request(whodunnit: remover.id) { position.destroy! }

      expect(position.reload.removed_by).to eq(remover)
    end

    it "is nil while the position is active" do
      expect(position.removed_by).to be_nil
    end

    it "is nil when nobody was attributed to the removal" do
      position.destroy!

      expect(position.reload.removed_by).to be_nil
    end
  end

  describe ".role_at_least?" do
    let(:event) { create(:event) }
    let(:user) { create(:user) }

    it "memoizes lookups in Current and invalidates when positions change" do
      expect(described_class.role_at_least?(user, event, :member)).to be(false)

      position = create(:organizer_position, event:, user:, role: :member)
      expect(described_class.role_at_least?(user, event, :member)).to be(true)

      queries = 0
      callback = lambda do |_name, _start, _finish, _id, payload|
        next if payload[:name] == "SCHEMA"

        queries += 1 if payload[:sql].include?("organizer_positions")
      end
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        expect(described_class.role_at_least?(user, event, :member)).to be(true)
      end
      expect(queries).to eq(0)

      position.destroy!
      expect(described_class.role_at_least?(user, event, :member)).to be(false)
    end
  end
end
