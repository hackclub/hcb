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

    context "across roles and parent organizations" do
      let(:parent) { create(:event) }
      let(:event) { create(:event, parent:) }

      def roles_on(event, user: self.user)
        %i[reader member manager].select { |role| described_class.role_at_least?(user, event, role) }
      end

      it "grants a position its own role and the ones below it", :aggregate_failures do
        { reader: %i[reader], member: %i[reader member], manager: %i[reader member manager] }.each do |role, granted|
          root = create(:event)
          holder = create(:organizer_position, event: root, role:).user

          expect(roles_on(root, user: holder)).to eq(granted), "#{role} on a root organization"
          expect(%w[reader member manager].select { |name| described_class.role_at_least?(holder, root, name) }).to eq(granted.map(&:to_s)), "#{role}, asked by name"
        end
      end

      it "inherits reader from any position on a parent, and everything from a parent's manager", :aggregate_failures do
        { reader: %i[reader], member: %i[reader], manager: %i[reader member manager] }.each do |role, granted|
          holder = create(:organizer_position, event: parent, role:).user

          expect(roles_on(event, user: holder)).to eq(granted), "#{role} on the parent organization"
        end
      end

      it "inherits through more than one level" do
        grandchild = create(:event, parent: event)
        create(:organizer_position, event: parent, user:, role: :manager)

        expect(roles_on(grandchild)).to eq(%i[reader member manager])
      end

      it "does not flow up to a parent or across to a sibling", :aggregate_failures do
        sibling = create(:event, parent:)
        create(:organizer_position, event:, user:, role: :manager)

        expect(roles_on(parent)).to be_empty
        expect(roles_on(sibling)).to be_empty
      end

      it "ignores other people's positions", :aggregate_failures do
        create(:organizer_position, event:, role: :manager)
        create(:organizer_position, event: parent, role: :manager)

        expect(roles_on(event)).to be_empty
        expect(roles_on(parent)).to be_empty
        expect(roles_on(event, user: nil)).to be_empty
      end

      it "grants admins everything and auditors nothing", :aggregate_failures do
        expect(roles_on(event, user: create(:user, :make_admin))).to eq(%i[reader member manager])
        expect(roles_on(event, user: create(:user, :make_auditor))).to be_empty
      end

      it "is false without an event or a role", :aggregate_failures do
        create(:organizer_position, event:, user:, role: :manager)

        expect(described_class.role_at_least?(user, nil, :reader)).to be(false)
        expect(described_class.role_at_least?(user, event, nil)).to be(false)
        expect(described_class.role_at_least?(create(:user, :make_admin), nil, :reader)).to be(false)
      end

      # Lists select a handful of columns. An organization loaded without
      # `parent_id` must not be mistaken for a root organization.
      it "still inherits from the parent when the organization was loaded without parent_id", :aggregate_failures do
        create(:organizer_position, event: parent, user:, role: :manager)

        [Event.select(:id).find(event.id), Event.select(:id, :name).find(event.id)].each do |partial|
          expect(partial.has_attribute?(:parent_id)).to be(false)
          expect(roles_on(partial)).to eq(%i[reader member manager])
          expect(partial.ancestor_ids).to eq([event.id, parent.id])
        end
      end

      it "treats a root organization loaded without parent_id as a root organization", :aggregate_failures do
        create(:organizer_position, event: parent, user:, role: :member)
        partial = Event.select(:id).find(parent.id)

        expect(roles_on(partial)).to eq(%i[reader member])
        expect(partial.ancestor_ids).to eq([parent.id])
      end
    end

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
