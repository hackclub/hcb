# frozen_string_literal: true

require "rails_helper"

# Records the per-policy equivalence specs don't build: nil, a class, a
# relation, a record with no org, STI subclasses, other states, and tokens
# scoped to one resource.
RSpec.describe "Authz conversions on records the equivalence specs don't build", type: :policy do
  # Web, plain v4, and v4 with each admin level, everywhere and for one resource.
  surfaces = {
    web: nil,
    v4: ["read write", nil],
    v4_admin: ["read write admin:read admin:write", nil],
    v4_admin_read: ["read write admin:read", nil],
    v4_admin_write: ["read write admin:write", nil],
    v4_resource_read: ["read write admin:things:read", "things"],
    v4_resource_write: ["read write admin:things:write", "things"],
    v4_other_resource: ["read write admin:others:read admin:others:write", "things"],
  }.freeze

  # Every rule where the facade answers differently from the Pundit original.
  # Pundit raising where Authz denies counts as the same answer: both refuse.
  # So does the same error on both sides, which most rules give for nil, a
  # class or a relation: those rows are there for the rules that don't.
  define_method(:differences) do |facade, records, user, rules: nil|
    legacy = AuthzEquivalence.legacy_for(facade)
    contexts = (@contexts ||= {})[user] ||= surfaces.transform_values { |(scopes, resource)| scopes ? authz_v4_context(user, scopes:, resource:) : user }
    contexts.flat_map do |surface, context|
      records.flat_map do |label, record|
        (rules || (AuthzEquivalence.rules(legacy) | AuthzEquivalence.rules(facade))).filter_map do |rule|
          pundit = AuthzEquivalence.outcome { legacy.new(context, record).public_send(rule) }
          authz = AuthzEquivalence.outcome { facade.new(context, record).public_send(rule) }
          next if pundit == authz || (AuthzEquivalence.raised?(pundit) && authz == :deny)

          "#{facade.name} #{surface}, #{label}: #{rule} was #{pundit} with Pundit, #{authz} with Authz"
        end
      end
    end
  end

  def card_charge(cardholder, events:)
    code = create(:hcb_code, hcb_code: "HCB-600-#{SecureRandom.hex(6)}")
    Api::Models::CardCharge.find(code.id).tap do
      allow(it).to receive_messages(stripe_card?: true, stripe_cardholder: cardholder, events:, event: events.first)
    end
  end

  def expense_on(report, klass = Reimbursement::Expense)
    klass.new(report:).tap { it.association(:event).target = report.event }
  end

  describe "every converted policy" do
    AuthorizationMatrix::PERSONAS.each do |persona|
      it "answers like Pundit for #{persona.to_s.tr("_", " ")}" do
        allow(User).to receive(:system_user).and_return(create(:user, email: User::SYSTEM_USER_EMAIL))
        event = authz_org
        user = authz_user(persona, event)
        owner = user || create(:user)
        own_report = ->(state = "draft", org: event) { Reimbursement::Report.new(event: org, user: owner, aasm_state: state) }
        # A revocation that's been scheduled but hasn't happened: readers lose
        # show?, managers keep the rest. No unmanage flag here, unlike the
        # equivalence spec, which turns it on for everyone.
        revocation_due = create(:g_suite, event:).tap { it.association(:revocation).target = GSuite::Revocation.new(aasm_state: "pending") }
        two_orgs = create(:hcb_code).tap { allow(it).to receive_messages(events: [create(:event), event], event: nil) }

        found = {
          TagPolicy                    => { "nil" => nil, "a tag with no org" => Tag.new, "the Tag class" => Tag, "the parent org" => event.parent, "a tag on the parent org" => create(:tag, event: event.parent) },
          DiscordPolicy                => { "the parent org" => event.parent, "a sub-org" => create(:event, parent: event) },
          SponsorPolicy                => { "nil" => nil, "the Sponsor class" => Sponsor, "a sponsor with no org" => Sponsor.new, "a relation" => Sponsor.all },
          TransactionPolicy            => { "nil" => nil, "the Transaction class" => Transaction, "a relation" => Transaction.all },
          GSuitePolicy                 => { "nil" => nil, "the GSuite class" => GSuite, "a relation" => GSuite.all, "a GSuite with no org" => GSuite.new },
          GSuiteAccountPolicy          => { "nil" => nil, "a GSuite with a revocation due" => revocation_due, "an account on it" => create(:g_suite_account, g_suite: revocation_due), "an account, no revocation" => create(:g_suite_account, g_suite: create(:g_suite, event:)), "the GSuiteAccount class" => GSuiteAccount, "a relation" => GSuiteAccount.all, "a GSuite with no org" => GSuite.new, "an account with no GSuite" => GSuiteAccount.new },
          GSuiteAliasPolicy            => { "nil" => nil, "an alias with no account" => GSuiteAlias.new },
          EmburseCardPolicy            => { "nil" => nil, "the EmburseCard class" => EmburseCard, "a relation" => EmburseCard.all, "a card with no org" => EmburseCard.new },
          EmburseCardRequestPolicy     => { "nil" => nil, "the EmburseCardRequest class" => EmburseCardRequest, "a relation" => EmburseCardRequest.all },
          EmburseTransactionPolicy     => { "nil" => nil, "the EmburseTransaction class" => EmburseTransaction, "a relation" => EmburseTransaction.all },
          AnnouncementPolicy           => {
            "nil"                     => nil,
            "one with no org"         => Announcement.new(author: owner),
            "HCB's draft"             => Announcement.new(event:, author: User.system_user),
            "the persona's draft"     => Announcement.new(event:, author: owner),
            "the persona's published" => Announcement.new(event:, author: owner, aasm_state: "published"),
            "one on the parent org"   => Announcement.new(event: event.parent, author: owner),
            "one on a demo org"       => Announcement.new(event: create(:event, :demo_mode), author: owner),
          },
          Announcement::BlockPolicy    => {
            "nil"                            => nil,
            "a block on the persona's draft" => Announcement::Block.new(announcement: Announcement.new(event:, author: owner)),
            "a block with no announcement"   => Announcement::Block.new,
          },
          Event::ApplicationPolicy     => { "nil" => nil, "the Event::Application class" => Event::Application },
          Event::FollowPolicy          => { "nil" => nil, "the persona's follow" => Event::Follow.new(event:, user: owner), "a follow with no org" => Event::Follow.new(user: owner), "someone's follow of the parent org" => Event::Follow.new(event: event.parent, user: create(:user)) },
          Event::ScopedTagPolicy       => { "nil" => nil, "a tag of the org" => Event::ScopedTag.new(parent_event: event), "a tag of the parent org" => Event::ScopedTag.new(parent_event: event.parent), "a tag of no org" => Event::ScopedTag.new },
          Reimbursement::ReportPolicy  => {
            "nil"                                                     => nil,
            "the Reimbursement::Report class"                         => Reimbursement::Report,
            "the persona's report, no org"                            => own_report.call(org: nil),
            "someone's on the parent org"                             => Reimbursement::Report.new(event: event.parent, user: create(:user)),
            "the persona's approved"                                  => own_report.call("reimbursement_approved"),
            "the persona's reimbursed"                                => own_report.call("reimbursed"),
            "the persona's reversed"                                  => own_report.call("reversed"),
            "the persona's requested"                                 => own_report.call("reimbursement_requested"),
            "someone's requested"                                     => Reimbursement::Report.new(event:, user: create(:user), aasm_state: "reimbursement_requested"),
            # Only a report saved with no org may be placed by its creator.
            "the persona's saved report, moved here from another org" => create(:reimbursement_report, user: owner, event: create(:event)).tap { it.event = event },
          },
          Reimbursement::ExpensePolicy => {
            "nil"                                  => nil,
            "an expense with no report"            => Reimbursement::Expense.new,
            "one on the persona's approved report" => expense_on(own_report.call("reimbursement_approved")),
            "a fee on the persona's submitted"     => expense_on(own_report.call("submitted"), Reimbursement::Expense::Fee),
            "mileage on the persona's draft"       => expense_on(own_report.call, Reimbursement::Expense::Mileage),
          },
          # Every type ReceiptsController and ReceiptablesController accept,
          # bar card charges (below) and ledger items.
          ReceiptablePolicy            => {
            "nil"                                       => nil,
            "a transaction on another org and this one" => two_orgs,
            "the persona's mileage"                     => expense_on(own_report.call, Reimbursement::Expense::Mileage),
            "the persona's fee"                         => expense_on(own_report.call, Reimbursement::Expense::Fee),
            "the persona's mileage on another org"      => expense_on(own_report.call(org: create(:event)), Reimbursement::Expense::Mileage),
            "a canonical transaction"                   => create(:canonical_transaction).tap { create(:canonical_event_mapping, canonical_transaction: it, event:) },
            "an Emburse transaction"                    => EmburseTransaction.new(event:),
            "an Emburse transaction with no org"        => EmburseTransaction.new,
            "a bank transaction"                        => create(:fee_relationship, event:).t_transaction,
            "a payment"                                 => Payment.new.tap { allow(it).to receive(:event).and_return(event) },
            "a payroll invoice"                         => Payroll::Invoice.new.tap { allow(it).to receive(:event).and_return(event) },
            "a Stripe authorization"                    => StripeAuthorization.new.tap { allow(it).to receive(:event).and_return(event) },
          },
        }.flat_map { |facade, records| differences(facade, records, user) }

        expect(found).to be_empty, found.join("\n")
      end
    end
  end

  # ReceiptsController and ReceiptablesController accept
  # receiptable_type=Api::Models::CardCharge, an HcbCode subclass. Pundit found
  # no policy for it (it looks up Api::Models::CardChargePolicy), so only org
  # members and admins could upload. Authz falls back to the parent model's
  # policy, so the cardholder may too, as they already could by naming the same
  # row as an HcbCode.
  describe "ReceiptablePolicy on a card charge named as Api::Models::CardCharge" do
    it "lets the cardholder upload, as it does for the same charge as an HcbCode (Pundit denied this)" do
      cardholder = create(:stripe_cardholder)
      charge = card_charge(cardholder, events: [create(:event)])

      expect(PunditLegacy::ReceiptablePolicy.new(cardholder.user, charge).upload?).to be_falsey
      expect(ReceiptablePolicy.new(cardholder.user, charge)).to have_attributes(upload?: true, link?: true, mark_no_or_lost?: true, link_modal?: true)
    end

    it "still denies someone who is neither the cardholder nor on the org" do
      charge = card_charge(create(:stripe_cardholder), events: [create(:event)])

      expect(ReceiptablePolicy.new(create(:user), charge).upload?).to be_falsey
      expect(ReceiptablePolicy.new(nil, charge).upload?).to be_falsey
    end

    it "answers like Pundit for org members and staff" do
      event = authz_org
      %i[reader member manager parent_manager auditor admin admin_pretending].each do |persona|
        user = authz_user(persona, event)
        charge = card_charge(create(:stripe_cardholder), events: [event])

        expect(differences(ReceiptablePolicy, { "someone else's charge" => charge }, user)).to be_empty
      end
    end
  end

  describe "Reimbursement::ExpensePolicy#user_made_expense?" do
    it "answers like Pundit for an expense whose report has no user" do
      event = authz_org
      expense = expense_on(Reimbursement::Report.new(event:))

      %i[signed_out outsider manager admin].each do |persona|
        found = differences(Reimbursement::ExpensePolicy, { "the expense" => expense }, authz_user(persona, event), rules: %i[user_made_expense? receiptable_upload?])
        expect(found).to be_empty, found.join("\n")
      end
    end
  end

  # The equivalence spec only checks that the facade has the method.
  describe "SponsorPolicy#permitted_attributes" do
    it "lets only admins who aren't pretending move a sponsor to another org" do
      event = authz_org
      allowed = AuthorizationMatrix::PERSONAS.select do |persona|
        SponsorPolicy.new(authz_user(persona, event), Sponsor).permitted_attributes.include?(:event_id)
      end

      expect(allowed).to eq(%i[admin])
    end

    it "permits what the Pundit policy did, on the web and in v4" do
      event = authz_org
      %i[signed_out manager auditor admin admin_pretending].each do |persona|
        user = authz_user(persona, event)
        [user, authz_v4_context(user), authz_v4_context(user, scopes: "read write admin:read"), authz_v4_context(user, scopes: "read write admin:write")].each do |context|
          expect(SponsorPolicy.new(context, Sponsor).permitted_attributes).to eq(PunditLegacy::SponsorPolicy.new(context, Sponsor).permitted_attributes)
        end
      end
    end
  end
end
