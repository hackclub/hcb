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

  it "forgets a removed position, on the org and below it" do
    position = create(:organizer_position, event: parent, role: :manager)
    position.destroy

    [parent, child, grandchild].each do |event|
      expect(described_class::ROLES.map { described_class.role_at_least?(position.user, event, it) }).to all(be(false))
      expect(OrganizerPosition.role_at_least?(position.user, event, :reader)).to be(false)
    end
  end

  it "holds no role on a record with no org" do
    manager = create(:organizer_position, event: parent, role: :manager).user

    expect(described_class::ROLES.map { described_class.role_at_least?(manager, nil, it) }).to all(be(false))
    expect(described_class::ROLES.map { OrganizerPosition.role_at_least?(manager, nil, it) }).to all(be(false))
  end

  # In v4, Authz policies hand model methods this wrapper (scoped_user).
  context "with the v4 API's ApiAdminContext as the user" do
    def context_for(user, scopes: "")
      ApiAdminContext.new(user, create(:api_token, user:, scopes:))
    end

    it "finds the wrapped user's positions" do
      manager = context_for(create(:organizer_position, event: parent, role: :manager).user)

      expect(OrganizerPosition.role_at_least?(manager, child, :manager)).to be(true)
      expect(OrganizerPosition.role_at_least?(manager, other, :reader)).to be(false)
    end

    it "keeps the admin shortcut behind the admin:write scope" do
      admin = create(:user, :make_admin)

      expect(OrganizerPosition.role_at_least?(context_for(admin), child, :reader)).to be(false)
      expect(OrganizerPosition.role_at_least?(context_for(admin, scopes: "admin:read"), child, :reader)).to be(false)
      expect(OrganizerPosition.role_at_least?(context_for(admin, scopes: "admin:write"), child, :manager)).to be(true)
    end
  end

  it "keeps OrganizerPosition.role_at_least?'s answers for a pretending admin and an auditor" do
    pretender = create(:user, :make_admin, pretend_is_not_admin: true)
    auditor = create(:user, :make_auditor)

    expect(described_class::ROLES.map { OrganizerPosition.role_at_least?(pretender, child, it) }).to all(be(false))
    expect(described_class::ROLES.map { OrganizerPosition.role_at_least?(auditor, child, it) }).to all(be(false))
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

    # Each example starts and ends with an empty Current.
    before { Current.reset }
    after { Current.reset }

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

    def position_for(user, event, role) = create(:organizer_position, event:, user:, role:)

    it "also keeps a no, so a denied check costs one lookup" do
      expect(described_class.role_at_least?(user, child, :member)).to be(false)

      expect(organizer_position_queries { described_class.role_at_least?(user, child, :member) }).to eq(0)
    end

    it "keeps each user's answer apart" do
      position_for(user, child, :manager)
      stranger = create(:user)

      expect(described_class.role_at_least?(user, child, :manager)).to be(true)
      expect(described_class::ROLES.map { described_class.role_at_least?(stranger, child, it) }).to all(be(false))
      expect(described_class.role_at_least?(user, child, :manager)).to be(true)
    end

    it "keeps each org's answer apart, siblings and unrelated orgs alike" do
      position_for(user, child, :manager)
      sibling = create(:event, parent:)

      expect(described_class.role_at_least?(user, child, :manager)).to be(true)
      [sibling, parent, other].each do |event|
        expect(described_class::ROLES.map { described_class.role_at_least?(user, event, it) }).to all(be(false))
      end
    end

    it "keeps each role's answer apart, whichever is asked first" do
      position_for(user, child, :member)

      expect(described_class::ROLES.map { described_class.role_at_least?(user, child, it) }).to eq([true, true, false])
      expect(described_class::ROLES.reverse.map { described_class.role_at_least?(user, child, it) }).to eq([false, true, true])

      Current.reset
      expect(described_class::ROLES.reverse.map { described_class.role_at_least?(user, child, it) }).to eq([false, true, true])
    end

    it "answers a role given as a symbol and as a string from the same entry" do
      position_for(user, child, :member)
      expect(described_class.role_at_least?(user, child, :member)).to be(true)

      expect(organizer_position_queries { described_class.role_at_least?(user, child, "member") }).to eq(0)
      expect(Current.role_at_least_cache.size).to eq(1)
    end

    it "never keeps an answer for a signed-out viewer or a record with no org" do
      described_class.role_at_least?(nil, child, :reader)
      described_class.role_at_least?(user, nil, :reader)

      expect(Current.role_at_least_cache).to be_blank
    end

    it "looks again once a position is created, having first said no" do
      expect(described_class.role_at_least?(user, child, :reader)).to be(false)

      position_for(user, child, :reader)
      expect(described_class.role_at_least?(user, child, :reader)).to be(true)
    end

    # Before the commit, not after it: the rest of the transaction acts on the answer.
    it "looks again inside the transaction that changes a position" do
      expect(described_class.role_at_least?(user, child, :member)).to be(false)

      ActiveRecord::Base.transaction(requires_new: true) do
        position = position_for(user, child, :member)
        expect(described_class.role_at_least?(user, child, :member)).to be(true)

        position.destroy!
        expect(described_class.role_at_least?(user, child, :member)).to be(false)
      end
    end

    it "looks again once an org above is deleted, taking its positions with it" do
      position_for(user, parent, :manager)
      expect(described_class.role_at_least?(user, grandchild, :manager)).to be(true)

      parent.destroy!
      expect(described_class.role_at_least?(user, grandchild, :manager)).to be(false)
    end

    it "looks again below an org whose position changed, not only on that org" do
      position = position_for(user, parent, :manager)
      expect(described_class.role_at_least?(user, grandchild, :manager)).to be(true)

      position.update!(role: :member)
      expect(described_class.role_at_least?(user, grandchild, :manager)).to be(false)
      expect(described_class.role_at_least?(user, grandchild, :reader)).to be(true)

      position.destroy!
      expect(described_class.role_at_least?(user, grandchild, :reader)).to be(false)
    end

    it "looks again for everyone once any position changes, as one user's change can't keep another's stale" do
      position_for(user, child, :manager)
      colleague = position_for(create(:user), child, :manager).user
      expect(described_class.role_at_least?(user, child, :manager)).to be(true)

      colleague.organizer_positions.sole.update!(role: :member)

      expect(organizer_position_queries { described_class.role_at_least?(user, child, :manager) }).to be > 0
    end

    it "looks again once a removed position is recovered" do
      position = position_for(user, child, :member)
      position.destroy!
      expect(described_class.role_at_least?(user, child, :member)).to be(false)

      position.recover
      expect(described_class.role_at_least?(user, child, :member)).to be(true)
    end

    it "looks again once the org's own parent changes" do
      position_for(user, parent, :manager)
      expect(described_class.role_at_least?(user, child, :manager)).to be(true)

      child.update!(parent: nil)
      expect(described_class.role_at_least?(user, child, :manager)).to be(false)
    end

    it "takes an org loaded without its parent_id" do
      position_for(user, parent, :manager)
      slim = Event.select(:id).find(child.id)

      expect(described_class.role_at_least?(user, slim, :manager)).to be(true)
      expect(described_class.role_at_least?(create(:user), slim, :reader)).to be(false)
    end

    # Each request and each job runs inside the executor, which starts with
    # an empty Current. Nothing here may outlive it.
    it "starts empty for the next request or job" do
      position_for(user, child, :manager)
      expect(described_class.role_at_least?(user, child, :manager)).to be(true)

      queries = organizer_position_queries do
        expect(Rails.application.executor.wrap { described_class.role_at_least?(user, child, :manager) }).to be(true)
      end
      expect(queries).to be > 0
    end

    it "is forgotten when Current resets" do
      position_for(user, child, :manager)
      expect(described_class.role_at_least?(user, child, :manager)).to be(true)

      Current.reset
      expect(organizer_position_queries { described_class.role_at_least?(user, child, :manager) }).to be > 0
    end

    it "isn't shared with another thread" do
      position_for(user, child, :manager)
      expect(described_class.role_at_least?(user, child, :manager)).to be(true)

      # The other thread reads through this example's transaction.
      queries = organizer_position_queries do
        elsewhere = Thread.new do
          ActiveRecord::Base.connection_pool.with_connection { described_class.role_at_least?(user, child, :manager) }
        end.value
        expect(elsewhere).to be(true)
      end
      expect(queries).to be > 0
    end

    describe "staff, who are never answered from the cache" do
      it "gives an admin every role, then nothing once they stop being one" do
        admin = create(:user, :make_admin)
        expect(OrganizerPosition.role_at_least?(admin, child, :manager)).to be(true)

        admin.update!(access_level: :user)
        expect(OrganizerPosition.role_at_least?(admin, child, :manager)).to be(false)
      end

      it "gives a user every role once they become an admin, whatever was answered before" do
        expect(OrganizerPosition.role_at_least?(user, child, :manager)).to be(false)

        user.update!(access_level: :admin)
        expect(OrganizerPosition.role_at_least?(user, child, :manager)).to be(true)
        expect(described_class.role_at_least?(user, child, :manager)).to be(false)
      end

      it "follows an admin's pretending, back and forth" do
        admin = create(:user, :make_admin)
        expect(OrganizerPosition.role_at_least?(admin, child, :manager)).to be(true)

        admin.update!(pretend_is_not_admin: true)
        expect(OrganizerPosition.role_at_least?(admin, child, :manager)).to be(false)

        admin.update!(pretend_is_not_admin: false)
        expect(OrganizerPosition.role_at_least?(admin, child, :manager)).to be(true)
      end

      it "decides the v4 admin shortcut by each token's scopes, whichever token asked first" do
        admin = create(:user, :make_admin)
        with_scope = ApiAdminContext.new(admin, create(:api_token, user: admin, scopes: "admin:write"))
        without_scope = ApiAdminContext.new(admin, create(:api_token, user: admin, scopes: ""))

        expect(OrganizerPosition.role_at_least?(without_scope, child, :manager)).to be(false)
        expect(OrganizerPosition.role_at_least?(with_scope, child, :manager)).to be(true)
        expect(OrganizerPosition.role_at_least?(without_scope, child, :manager)).to be(false)
      end
    end

    describe "through a policy" do
      let(:recipient) { create(:payment_recipient, event: child) }

      def allowed?(rule = :show?, as: user, api: nil) = Authz::PaymentRecipientPolicy.new(recipient, user: as, api:).apply(rule)

      it "answers the Authz policy and OrganizerPosition.role_at_least? from one entry" do
        position_for(user, child, :member)
        expect(OrganizerPosition.role_at_least?(user, child, :member)).to be(true)

        expect(organizer_position_queries { expect(allowed?).to be(true) }).to eq(0)
        expect(organizer_position_queries { expect(Authz::PaymentRecipientPolicy.new(recipient, user:).apply(:destroy?)).to be(true) }).to eq(0)
      end

      it "follows a position through being added, lowered and removed" do
        expect(allowed?).to be(false)

        position = position_for(user, child, :member)
        expect(allowed?).to be(true)

        position.update!(role: :reader)
        expect(allowed?).to be(false)

        position.update!(role: :manager)
        expect(allowed?(:destroy?)).to be(true)

        position.destroy!
        expect(allowed?(:destroy?)).to be(false)
      end

      it "doesn't hand one user's yes to the next user checked" do
        position_for(user, child, :manager)

        expect(allowed?).to be(true)
        expect(allowed?(as: create(:user))).to be(false)
        expect(allowed?(as: nil)).to be(false)
      end

      it "gives a v4 admin token its shortcut only with admin:write, whichever token asked first" do
        admin = create(:user, :make_admin)
        with_scope = Authz::ApiAccess.new(token: create(:api_token, user: admin, scopes: "admin:write"), resource: nil)
        without_scope = Authz::ApiAccess.new(token: create(:api_token, user: admin, scopes: "admin:read"), resource: nil)

        expect(allowed?(as: admin, api: without_scope)).to be(false)
        expect(allowed?(as: admin, api: with_scope)).to be(true)
        expect(allowed?(as: admin, api: without_scope)).to be(false)
      end
    end

    describe "when the org tree moves or a transaction rolls back" do
      it "looks again once an org further up the tree moves" do
        position_for(user, parent, :manager)
        expect(described_class.role_at_least?(user, grandchild, :manager)).to be(true)

        child.update!(parent: nil)
        expect(described_class.role_at_least?(user, grandchild, :manager)).to be(false)
      end

      it "looks again once another copy of the org is moved" do
        position_for(user, parent, :manager)
        expect(described_class.role_at_least?(user, child, :manager)).to be(true)

        Event.find(child.id).update!(parent: nil)
        expect(described_class.role_at_least?(user, child, :manager)).to be(false)
      end

      it "looks again once a new position is rolled back" do
        expect(described_class.role_at_least?(user, child, :manager)).to be(false)

        ActiveRecord::Base.transaction(requires_new: true) do
          position_for(user, child, :manager)
          expect(described_class.role_at_least?(user, child, :manager)).to be(true)
          raise ActiveRecord::Rollback
        end

        expect(described_class.role_at_least?(user, child, :manager)).to be(false)
      end

      it "looks again once a position's new role is rolled back" do
        position = position_for(user, child, :member)

        ActiveRecord::Base.transaction(requires_new: true) do
          position.update!(role: :manager)
          expect(described_class.role_at_least?(user, child, :manager)).to be(true)
          raise ActiveRecord::Rollback
        end

        expect(described_class.role_at_least?(user, child, :manager)).to be(false)
      end

      it "looks again once a position's removal is rolled back" do
        position = position_for(user, child, :member)

        ActiveRecord::Base.transaction(requires_new: true) do
          position.destroy!
          expect(described_class.role_at_least?(user, child, :member)).to be(false)
          raise ActiveRecord::Rollback
        end

        expect(described_class.role_at_least?(user, child, :member)).to be(true)
      end

      it "looks again once an org's move is rolled back" do
        position_for(user, parent, :manager)
        grandchild

        ActiveRecord::Base.transaction(requires_new: true) do
          child.update!(parent: nil)
          expect(described_class.role_at_least?(user, grandchild, :manager)).to be(false)
          raise ActiveRecord::Rollback
        end

        expect(described_class.role_at_least?(user, grandchild, :manager)).to be(true)
      end
    end
  end
end
