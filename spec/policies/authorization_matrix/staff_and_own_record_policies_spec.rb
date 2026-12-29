# frozen_string_literal: true

require "rails_helper"

# Who passes the rules of the staff-only and own-record policies, on the web
# and in v4.
#
# None of these policies is reached from v4 or MCP today. The v4 columns pin
# what a token would get if one ever were: admin and auditor powers need the
# admin scopes.
module StaffAndOwnRecordMatrix
  STAFF_WRITE = %i[admin].freeze
  STAFF_READ = %i[auditor admin].freeze
  STAFF = %i[auditor admin admin_pretending].freeze
  # Enough of v4 for rules that never look at staff or roles.
  V4_SAMPLE = %i[outsider admin].freeze
  SIGNED_IN = (AuthorizationMatrix::PERSONAS - %i[signed_out]).freeze
  TEAM = %i[reader member manager].freeze

  # A rule only staff pass: everyone on the web, then staff in v4 with a
  # plain token, with both admin scopes, and with only the other level's scope.
  def staff_rule_matrix(rule, level, record:)
    web = level == :write ? STAFF_WRITE : STAFF_READ
    other_level = level == :write ? "admin:read" : "admin:write"

    describe "#{rule} (staff #{level})" do
      rule_matrix rule, record:, web: web
      rule_matrix rule, record:, v4: [], personas: STAFF

      context "with a token holding both admin scopes" do
        rule_matrix rule, record:, v4_scopes: "read write admin:read admin:write", v4: web + %i[admin_pretending], personas: STAFF
      end

      context "with a token holding only #{other_level}" do
        rule_matrix rule, record:, v4_scopes: "read write #{other_level}", v4: [], personas: STAFF
      end
    end
  end

  # new? and edit? answer as the rule they alias.
  def alias_matrix(rule, level, record:)
    describe "#{rule} (alias)" do
      rule_matrix rule, record:, web: level == :write ? STAFF_WRITE : STAFF_READ, personas: %i[manager] + STAFF
    end
  end
end

RSpec.describe ApiTokenPolicy, type: :policy do
  extend StaffAndOwnRecordMatrix

  staff_rule_matrix :make_eternal?, :write, record: ->(_event) { ApiToken.new }
end

RSpec.describe CheckPolicy, type: :policy do
  extend StaffAndOwnRecordMatrix

  staff_rule_matrix :show?, :read, record: ->(_event) { Check.new }
end

RSpec.describe ContractPolicy, type: :policy do
  extend StaffAndOwnRecordMatrix

  contract = ->(_event) { Contract.new }

  %i[create? void? reissue?].each { |rule| staff_rule_matrix rule, :write, record: contract }
  alias_matrix :new?, :write, record: contract
end

RSpec.describe EventTagPolicy, type: :policy do
  extend StaffAndOwnRecordMatrix

  tag = ->(_event) { EventTag.new }

  %i[create? destroy? toggle_event_tag?].each { |rule| staff_rule_matrix rule, :write, record: tag }
  alias_matrix :new?, :write, record: tag
end

RSpec.describe FeePolicy, type: :policy do
  extend StaffAndOwnRecordMatrix

  fee = ->(event) { event.fees.build }

  staff_rule_matrix :create?, :write, record: fee
  alias_matrix :new?, :write, record: fee
end

RSpec.describe GSuite::RevocationPolicy, type: :policy do
  extend StaffAndOwnRecordMatrix

  revocation = ->(_event) { GSuite::Revocation.new }

  %i[create? destroy?].each { |rule| staff_rule_matrix rule, :write, record: revocation }
  alias_matrix :new?, :write, record: revocation
end

RSpec.describe StripeCard::PersonalizationDesignPolicy, type: :policy do
  extend StaffAndOwnRecordMatrix

  design = ->(_event) { StripeCard::PersonalizationDesign.new }

  staff_rule_matrix :show?, :read, record: design
  %i[make_common? make_unlisted?].each { |rule| staff_rule_matrix rule, :write, record: design }
end

RSpec.describe Governance::Admin::Transfer::LimitPolicy, type: :policy do
  extend StaffAndOwnRecordMatrix

  limit = ->(_event) { Governance::Admin::Transfer::Limit.new }

  staff_rule_matrix :history?, :write, record: limit

  # No persona is a superadmin: nobody in the matrix may change a limit.
  describe "update? for everyone short of superadmin" do
    rule_matrix :update?, record: limit, web: [], v4: []

    context "with a token holding both admin scopes" do
      rule_matrix :update?, record: limit, v4_scopes: "read write admin:read admin:write", v4: [], personas: StaffAndOwnRecordMatrix::STAFF
    end
  end

  describe "edit? for everyone short of superadmin" do
    rule_matrix :edit?, record: limit, web: [], personas: %i[manager] + StaffAndOwnRecordMatrix::STAFF
  end

  describe "update? for superadmins" do
    let(:superadmin) { create(:user, access_level: :superadmin) }
    let(:user_session) { create(:user_session, user: superadmin) }
    let(:record) { Governance::Admin::Transfer::Limit.new }

    it "allows a superadmin, and edit? follows" do
      expect(described_class.new(record, user: superadmin, user_session:).apply(:update?)).to be(true)
      expect(described_class.new(record, user: superadmin, user_session:).apply(:edit?)).to be(true)
    end

    it "allows a superadmin pretending not to be an admin" do
      superadmin.update!(pretend_is_not_admin: true)

      expect(described_class.new(record, user: superadmin, user_session:).apply(:update?)).to be(true)
    end

    it "denies an admin impersonating a superadmin, and edit? follows" do
      user_session = create(:user_session, user: superadmin, impersonated_by: create(:user, :make_admin))

      expect(described_class.new(record, user: superadmin, user_session:).apply(:update?)).to be(false)
      expect(described_class.new(record, user: superadmin, user_session:).apply(:edit?)).to be(false)
    end

    it "lets a superadmin read the history, but not while pretending" do
      expect(described_class.new(record, user: superadmin, user_session:).apply(:history?)).to be(true)

      superadmin.update!(pretend_is_not_admin: true)
      expect(described_class.new(record, user: superadmin, user_session:).apply(:history?)).to be(false)
    end
  end
end

RSpec.describe CanonicalTransactionPolicy, type: :policy do
  extend StaffAndOwnRecordMatrix

  # Reloaded: creating the transaction caches its `event` as nil, before the
  # mapping exists.
  on_org = ->(event) { create(:canonical_event_mapping, event:).canonical_transaction.reload }
  on_no_org = ->(_event) { create(:canonical_transaction) }
  team = StaffAndOwnRecordMatrix::TEAM

  # Direct positions only: the parent org's team and admins who are pretending get nothing.
  describe "show? on the org" do
    rule_matrix :show?, record: on_org, web: team + %i[auditor admin], v4: team

    context "with a token holding both admin scopes" do
      rule_matrix :show?, record: on_org, v4_scopes: "read write admin:read admin:write",
                          v4: team + %i[auditor admin admin_pretending], personas: %i[outsider member parent_manager] + StaffAndOwnRecordMatrix::STAFF
    end

    context "with a token holding only admin:write" do
      rule_matrix :show?, record: on_org, v4_scopes: "read write admin:write", v4: [], personas: StaffAndOwnRecordMatrix::STAFF
    end
  end

  describe "show? on no org" do
    rule_matrix :show?, record: on_no_org, web: %i[auditor admin], v4: []
  end

  # The org's own team can't recategorise or touch fees.
  %i[set_category? waive_fee? unwaive_fee?].each do |rule|
    staff_rule_matrix rule, :write, record: on_org
  end

  # waive_fee and unwaive_fee are asked as `authorize CanonicalTransaction`.
  %i[waive_fee? unwaive_fee?].each do |rule|
    describe "#{rule} asked about the class" do
      rule_matrix rule, record: ->(_event) { CanonicalTransaction }, web: %i[admin], personas: %i[manager] + StaffAndOwnRecordMatrix::STAFF
    end
  end

  it "denies someone whose position on the org was removed" do
    event = authz_org
    position = authz_accept(create(:organizer_position, event:, role: :manager))
    record = instance_exec(event, &on_org)
    expect(described_class.new(record, user: position.user).apply(:show?)).to be(true)

    position.destroy!

    expect(described_class.new(record.reload, user: position.user).apply(:show?)).to be_falsey
  end
end

RSpec.describe CanonicalPendingTransactionPolicy, type: :policy do
  extend StaffAndOwnRecordMatrix

  on_org = ->(event) { create(:canonical_pending_event_mapping, event:).canonical_pending_transaction }
  on_no_org = ->(_event) { create(:canonical_pending_transaction) }
  team = StaffAndOwnRecordMatrix::TEAM

  describe "show? on the org" do
    rule_matrix :show?, record: on_org, web: team + %i[auditor admin], v4: team
  end

  describe "show? on no org" do
    rule_matrix :show?, record: on_no_org, web: %i[auditor admin], v4: []
  end

  describe "update? on no org" do
    rule_matrix :update?, record: on_no_org, web: %i[admin], v4: []
  end

  staff_rule_matrix :set_category?, :write, record: on_org

  it "denies someone whose position on the org was removed" do
    event = authz_org
    position = authz_accept(create(:organizer_position, event:, role: :manager))
    record = instance_exec(event, &on_org)
    expect(described_class.new(record, user: position.user).apply(:show?)).to be(true)

    position.destroy!

    expect(described_class.new(record.reload, user: position.user).apply(:show?)).to be_falsey
  end
end

RSpec.describe MailboxAddressPolicy, type: :policy do
  signed_in = StaffAndOwnRecordMatrix::SIGNED_IN
  v4_sample = StaffAndOwnRecordMatrix::V4_SAMPLE
  own = ->(_event, user) { MailboxAddress.new(user:) }
  someone_elses = ->(_event) { MailboxAddress.new(user: create(:user)) }

  describe "create?" do
    rule_matrix :create?, record: own, web: signed_in
    rule_matrix :create?, record: own, v4: v4_sample, personas: %i[signed_out] + v4_sample
  end

  describe "new? (alias)" do
    rule_matrix :new?, record: own, web: %i[outsider], personas: %i[signed_out outsider]
  end

  %i[show? activate?].each do |rule|
    describe "#{rule} on the viewer's own address" do
      rule_matrix rule, record: own, web: signed_in, personas: signed_in
      rule_matrix rule, record: own, v4: v4_sample, personas: v4_sample
    end

    # Staff included: nobody opens someone else's address.
    describe "#{rule} on someone else's address" do
      rule_matrix rule, record: someone_elses, web: []
      rule_matrix rule, record: someone_elses, v4_scopes: "read write admin:read admin:write", v4: [], personas: StaffAndOwnRecordMatrix::STAFF
    end
  end
end

RSpec.describe User::ReceiptEmailPolicy, type: :policy do
  signed_in = StaffAndOwnRecordMatrix::SIGNED_IN
  v4_sample = StaffAndOwnRecordMatrix::V4_SAMPLE
  own = ->(_event, user) { User::ReceiptEmail.new(user:) }
  someone_elses = ->(_event) { User::ReceiptEmail.new(user: create(:user)) }

  %i[read? create? verify? resend? destroy?].each do |rule|
    describe "#{rule} on the viewer's own receipt email" do
      rule_matrix rule, record: own, web: signed_in, personas: signed_in
      rule_matrix rule, record: own, v4: v4_sample, personas: v4_sample
    end

    # Staff included: receipt emails are owner-only.
    describe "#{rule} on someone else's receipt email" do
      rule_matrix rule, record: someone_elses, web: []
      rule_matrix rule, record: someone_elses, v4_scopes: "read write admin:read admin:write", v4: [], personas: StaffAndOwnRecordMatrix::STAFF
    end
  end
end

RSpec.describe TourPolicy, type: :policy do
  signed_in = StaffAndOwnRecordMatrix::SIGNED_IN
  v4_sample = StaffAndOwnRecordMatrix::V4_SAMPLE
  own = ->(_event, user) { Tour.new(tourable: OrganizerPosition.new(user:)) }
  someone_elses = ->(_event) { Tour.new(tourable: OrganizerPosition.new(user: create(:user))) }

  %i[mark_complete? set_step?].each do |rule|
    describe "#{rule} on the viewer's own tour" do
      rule_matrix rule, record: own, web: signed_in, personas: signed_in
      rule_matrix rule, record: own, v4: v4_sample, personas: v4_sample
    end

    describe "#{rule} on someone else's tour" do
      rule_matrix rule, record: someone_elses, web: []
      rule_matrix rule, record: someone_elses, v4_scopes: "read write admin:read admin:write", v4: [], personas: StaffAndOwnRecordMatrix::STAFF
    end
  end
end

RSpec.describe SuggestedPairingPolicy, type: :policy do
  signed_in = StaffAndOwnRecordMatrix::SIGNED_IN
  v4_sample = StaffAndOwnRecordMatrix::V4_SAMPLE
  pairing = ->(owner, receiptable = nil) { SuggestedPairing.new(receipt: Receipt.new(user: owner, receiptable:)) }
  own = ->(_event, user) { pairing.call(user) }
  own_paired = ->(_event, user) { pairing.call(user, Reimbursement::Expense.new) }
  someone_elses = ->(_event) { pairing.call(create(:user)) }

  %i[ignore? accept?].each do |rule|
    describe "#{rule} on the viewer's own unpaired receipt" do
      rule_matrix rule, record: own, web: signed_in, personas: signed_in
      rule_matrix rule, record: own, v4: v4_sample, personas: v4_sample
    end

    describe "#{rule} on the viewer's own receipt that's already paired" do
      rule_matrix rule, record: own_paired, web: [], personas: signed_in
    end

    describe "#{rule} on someone else's unpaired receipt" do
      rule_matrix rule, record: someone_elses, web: []
      rule_matrix rule, record: someone_elses, v4_scopes: "read write admin:read admin:write", v4: [], personas: StaffAndOwnRecordMatrix::STAFF
    end
  end
end

RSpec.describe WebauthnCredentialPolicy, type: :policy do
  signed_in = StaffAndOwnRecordMatrix::SIGNED_IN
  v4_sample = StaffAndOwnRecordMatrix::V4_SAMPLE
  own = ->(_event, user) { WebauthnCredential.new(user:) }
  someone_elses = ->(_event) { WebauthnCredential.new(user: create(:user)) }

  describe "destroy? on the viewer's own key" do
    rule_matrix :destroy?, record: own, web: signed_in, personas: signed_in
    rule_matrix :destroy?, record: own, v4: v4_sample, personas: v4_sample
  end

  describe "destroy? on someone else's key" do
    rule_matrix :destroy?, record: someone_elses, web: %i[admin]
    rule_matrix :destroy?, record: someone_elses, v4: [], personas: StaffAndOwnRecordMatrix::STAFF

    context "with a token holding only admin:read" do
      rule_matrix :destroy?, record: someone_elses, v4_scopes: "read write admin:read", v4: [], personas: StaffAndOwnRecordMatrix::STAFF
    end

    context "with a token holding admin:write" do
      rule_matrix :destroy?, record: someone_elses, v4_scopes: "read write admin:write", v4: %i[admin admin_pretending], personas: StaffAndOwnRecordMatrix::STAFF
    end
  end

  it "refuses a signed-out visitor on a key that has an owner" do
    expect(described_class.new(WebauthnCredential.new(user: create(:user)), user: nil).apply(:destroy?)).to be_falsey
  end
end
