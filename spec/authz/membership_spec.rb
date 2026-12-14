# frozen_string_literal: true

require "rails_helper"

# Rules use Authz::Membership.role_at_least? and list scopes use
# .events_where. If they ever disagree, a page could list an org its rules
# refuse, or hide one they allow.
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

          it "#{expected ? "is" : "isn't"} a #{checked} of the #{org}, in rules, scopes and OrganizerPosition alike" do
            event = public_send(org)
            expect(described_class.role_at_least?(user, event, checked)).to eq(expected)
            expect(described_class.events_where(user, checked).include?(event)).to eq(expected)
            expect(OrganizerPosition.role_at_least?(user, event, checked)).to eq(expected)
          end
        end
      end

      it "holds no role on an unrelated org" do
        expect(described_class::ROLES.map { described_class.role_at_least?(user, other, it) }).to all(be(false))
        expect(described_class::ROLES.map { described_class.events_where(user, it).include?(other) }).to all(be(false))
      end
    end
  end

  it "gives a signed-out viewer nothing" do
    expect(described_class.role_at_least?(nil, child, :reader)).to be(false)
    expect(described_class.events_where(nil, :reader)).to be_empty
  end

  it "doesn't treat staff as members; OrganizerPosition.role_at_least? adds the admin shortcut" do
    admin = create(:user, :make_admin)

    expect(described_class.role_at_least?(admin, child, :manager)).to be(false)
    expect(described_class.events_where(admin, :reader)).to be_empty
    expect(OrganizerPosition.role_at_least?(admin, child, :manager)).to be(true)
  end

  it "refuses an unknown role" do
    expect { described_class.role_at_least?(nil, child, :owner) }.to raise_error(ArgumentError, /unknown role/)
    expect { described_class.events_where(nil, :owner) }.to raise_error(ArgumentError, /unknown role/)
  end
end
