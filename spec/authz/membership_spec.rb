# frozen_string_literal: true

require "rails_helper"

RSpec.describe Authz::Membership do
  let(:parent) { create(:event) }
  let(:child) { create(:event, parent:) }
  let(:grandchild) { create(:event, parent: child) }
  let(:other) { create(:event) }

  # [where the position is, its role] => the roles the user holds on each org
  cases = {
    [:child, :reader]   => { parent: [], child: %w[reader], grandchild: %w[reader] },
    [:child, :member]   => { parent: [], child: %w[reader member], grandchild: %w[reader] },
    [:child, :manager]  => { parent: [], child: %w[reader member manager], grandchild: %w[reader member manager] },
    [:parent, :reader]  => { parent: %w[reader], child: %w[reader], grandchild: %w[reader] },
    [:parent, :member]  => { parent: %w[reader member], child: %w[reader], grandchild: %w[reader] },
    [:parent, :manager] => { parent: %w[reader member manager], child: %w[reader member manager], grandchild: %w[reader member manager] },
  }

  cases.each do |(on, role), holds|
    context "with a #{role} position on the #{on}" do
      let(:user) { create(:organizer_position, event: public_send(on), role:).user }

      holds.each do |org, roles|
        described_class::ROLES.each do |checked|
          expected = roles.include?(checked)

          it "#{expected ? "is" : "isn't"} a #{checked} of the #{org}, here and in OrganizerPosition alike" do
            event = public_send(org)
            expect(described_class.role_at_least?(user, event, checked)).to eq(expected)
            expect(OrganizerPosition.role_at_least?(user, event, checked)).to eq(expected)
          end
        end
      end

      it "holds no role on an unrelated org" do
        expect(described_class::ROLES.map { described_class.role_at_least?(user, other, it) }).to all(be(false))
      end
    end
  end

  it "gives a signed-out viewer nothing" do
    expect(described_class.role_at_least?(nil, child, :reader)).to be(false)
  end

  it "doesn't treat staff as members; OrganizerPosition.role_at_least? adds the admin shortcut" do
    admin = create(:user, :make_admin)

    expect(described_class.role_at_least?(admin, child, :manager)).to be(false)
    expect(OrganizerPosition.role_at_least?(admin, child, :manager)).to be(true)
  end

  it "knows every OrganizerPosition role, so a new one gets its rules decided here" do
    expect(described_class::ROLES).to eq(OrganizerPosition.roles.keys)
  end

  it "refuses an unknown role, in OrganizerPosition too, rather than quietly denying" do
    expect { described_class.role_at_least?(nil, child, :owner) }.to raise_error(ArgumentError, /unknown role/)
    expect { OrganizerPosition.role_at_least?(create(:user), child, :owner) }.to raise_error(ArgumentError, /unknown role/)
  end

  describe "a soft-deleted parent org" do
    let!(:user) { create(:organizer_position, event: parent, role: :manager).user }

    it "stops making its managers managers of its children once deleted, as its positions go with it" do
      child
      parent.destroy

      expect(described_class.role_at_least?(user, child, :reader)).to be(false)
    end

    # Roles come from positions, and the walk up the tree ignores soft deletes,
    # so a position left on a deleted parent still counts.
    it "still counts a position left behind on it" do
      child
      parent.update_column(:deleted_at, Time.current)

      expect(described_class.role_at_least?(user, child, :manager)).to be(true)
    end
  end

  describe "caching" do
    let(:user) { create(:user) }

    def organizer_position_queries(&block)
      count = 0
      counter = lambda do |*, payload|
        count += 1 if payload[:name] != "SCHEMA" && payload[:sql].include?("organizer_positions")
      end
      ActiveSupport::Notifications.subscribed(counter, "sql.active_record", &block)
      count
    end

    it "answers again from the cache for the rest of the request" do
      create(:organizer_position, event: child, user:, role: :member)
      expect(described_class.role_at_least?(user, child, :member)).to be(true)

      expect(organizer_position_queries { described_class.role_at_least?(user, child, :member) }).to eq(0)
    end

    it "looks again once a position is saved or deleted" do
      position = create(:organizer_position, event: child, user:, role: :member)
      expect(described_class.role_at_least?(user, child, :manager)).to be(false)

      position.update!(role: :manager)
      expect(described_class.role_at_least?(user, child, :manager)).to be(true)

      position.destroy!
      expect(described_class.role_at_least?(user, child, :manager)).to be(false)
    end
  end
end
