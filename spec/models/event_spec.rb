# frozen_string_literal: true

require "rails_helper"

RSpec.describe Event, type: :model do
  let_it_be(:event) { create(:event) }

  it "is valid" do
    expect(event).to be_valid
  end

  it "defaults to approved" do
    expect(event).to be_approved
  end

  describe "#category" do
    let(:event) { create(:event) }

    def tag!(*names)
      event.event_tags << names.map { |name| EventTag.create!(name:) }
    end

    it "is nonprofit without a category tag" do
      tag!(EventTag::Tags::YSWS)

      expect(event.category).to eq("nonprofit")
    end

    it "uses the tag that takes precedence" do
      tag!(EventTag::Tags::CLIMATE)
      expect(event.category).to eq("climate")

      tag!(EventTag::Tags::HACK_CLUB)
      expect(event.category).to eq("hack_club")

      tag!(EventTag::Tags::HACKATHON)
      expect(event.category).to eq("hackathon")

      tag!(EventTag::Tags::ROBOTICS_TEAM)
      expect(event.category).to eq("robotics_team")
    end

    it "is hack_club_hq on a Hack Club plan, whatever the tags" do
      tag!(EventTag::Tags::ROBOTICS_TEAM)
      event.plan.update!(type: Event::Plan::HackClubAffiliate.name)

      expect(Event.find(event.id).category).to eq("hack_club_hq")
    end
  end

  describe "#merchants and #merchant_name" do
    let(:event) { create(:event) }

    before do
      allow(YellowPages::Merchant).to receive(:lookup).and_return(double(name: nil))
    end

    def card_charge(network_id:, name: "CORNER BAKERY", ledger: event.ledger, status: "settled")
      raw = create(:raw_pending_stripe_transaction)
      raw.update_columns(stripe_transaction: raw.stripe_transaction.merge("merchant_data" => { "name" => name, "network_id" => network_id, "category" => "bakeries" }))
      charge = raw.card_charge
      charge.update_columns(merchant_network_id: network_id)

      item = create(:ledger_item)
      Ledger::Mapping.create!(ledger:, ledger_item: item, on_primary_ledger: true)
      item.update_columns(amount_cents: -10_00, ct_count: 1, status:, linked_object_type: "CardCharge", linked_object_id: charge.id)
      item
    end

    it "lists each merchant once, most charged first, named by YellowPages or else by Stripe" do
      allow(YellowPages::Merchant).to receive(:lookup).with(network_id: "2").and_return(double(name: "Hardware Co"))
      card_charge(network_id: "1")
      card_charge(network_id: "1")
      card_charge(network_id: "2", name: "HARDWARE STORE")

      expect(event.merchants).to eq([
                                      { id: "1", name: "Corner Bakery", count: 2 },
                                      { id: "2", name: "Hardware Co", count: 1 }
                                    ])
      expect(event.merchants(limit: 1)).to eq([{ id: "1", name: "Corner Bakery", count: 2 }])
    end

    it "includes declined charges and card grant ledgers, and skips other organizations" do
      allow_any_instance_of(CardGrant).to receive(:transfer_money)
      card_grant = create(:card_grant, event:, stripe_card: nil)
      card_charge(network_id: "1", status: "declined")
      card_charge(network_id: "2", ledger: card_grant.ledger, name: "GRANT SHOP")
      card_charge(network_id: "3", ledger: create(:event).ledger)

      expect(event.merchants.map { |merchant| merchant[:id] }).to contain_exactly("1", "2")
      expect(event.merchant_name("2")).to eq("Grant Shop")
    end

    it "names one merchant without loading the rest" do
      card_charge(network_id: "1")
      allow(YellowPages::Merchant).to receive(:lookup).with(network_id: "9").and_return(double(name: "Known Co"))

      expect(event.merchant_name("1")).to eq("Corner Bakery")
      expect(event.merchant_name("9")).to eq("Known Co")
      expect(event.merchant_name("nope")).to be_nil
    end
  end

  describe "#organizer_contact_emails" do
    let_it_be(:manager) { create(:user) }
    let_it_be(:member) { create(:user) }

    before do
      create(:organizer_position, event:, user: manager, role: :manager)
      create(:organizer_position, event:, user: member, role: :member)
      event.config.update!(contact_email: "team@example.invalid")
    end

    it "lists every organizer plus the contact email" do
      expect(event.organizer_contact_emails).to contain_exactly(manager.email_address_with_name, member.email_address_with_name, "team@example.invalid")
    end

    it "limits to managers" do
      expect(event.organizer_contact_emails(only_managers: true)).to contain_exactly(manager.email_address_with_name, "team@example.invalid")
    end

    it "filters organizers through the block" do
      expect(event.organizer_contact_emails { |users| users.excluding(manager) }).to contain_exactly(member.email_address_with_name, "team@example.invalid")
    end

    it "leaves out the contact email when asked" do
      expect(event.organizer_contact_emails(include_contact_email: false)).to contain_exactly(manager.email_address_with_name, member.email_address_with_name)
    end

    it "leaves out a blank contact email" do
      event.config.update!(contact_email: "")

      expect(event.organizer_contact_emails).to contain_exactly(manager.email_address_with_name, member.email_address_with_name)
    end
  end

  describe "#balance_v2_cents" do
    before do
      tx1 = create(:canonical_transaction, amount_cents: 100)
      tx2 = create(:canonical_transaction, amount_cents: 300)
      create(:canonical_event_mapping, canonical_transaction: tx1, event:)
      create(:canonical_event_mapping, canonical_transaction: tx2, event:)
    end

    it "calculates a value from canonical transactions" do
      result = event.balance_v2_cents

      expect(result).to eql(400).and eql(event.balance)
    end
  end

  describe "#total_raised and #total_spent_cents" do
    def add_item(amount_cents, category_slug: nil)
      ct = create(:canonical_transaction, amount_cents:, date: Date.current, memo: "Transaction of #{amount_cents}", category_slug:)
      create(:canonical_event_mapping, canonical_transaction: ct, event:)
      item = create(:ledger_item, amount_cents:, datetime: Time.current, canonical_transactions: [ct])
      Ledger::Mapping.create!(ledger: event.ledger, ledger_item: item, on_primary_ledger: true)
      item
    end

    it "takes repayments off both totals instead of counting them as revenue" do
      add_item(2500)
      marked, transferred = add_item(-500), add_item(-200) # no category
      add_item(-300)
      repay_by_marking(marked, repaying: add_item(500))
      repay_by_transfer(transferred, incoming: add_item(200))

      expect(event.total_raised).to eq(2500)
      expect(event.total_spent_cents).to eq(300)
    end

    it "counts a rejected repayment transfer as revenue" do
      repay_by_transfer(add_item(-500), incoming: add_item(500), state: :rejected)

      expect(event.total_raised).to eq(500)
      expect(event.total_spent_cents).to eq(500)
    end
  end

  describe "private" do
    before do
      create(:fee_relationship, fee_applies: true, event:, fee_amount: 10010)
      fee_payment = create(:transaction, amount: -10)
      create(:fee_relationship, is_fee_payment: true, event:, t_transaction: fee_payment)
    end
  end

  describe "#search_name" do
    context "when the search is a partial match" do
      it "returns the event" do
        event = create(:event, name: "Now in Ukraine")

        expect(Event.search_name("now in ukraine")).to contain_exactly(event)
        expect(Event.search_name("now in")).to contain_exactly(event)
        expect(Event.search_name("now")).to contain_exactly(event)
      end
    end
  end

  describe "total_fee_payments_v2_cents" do
    it "handles fee payments with an unknown hcb code" do
      # There are a few fee payments in prod that DON'T have an HCB-700 code.

      event = create(:event)

      expect {
        cem = create(
          :canonical_event_mapping,
          canonical_transaction: create(:canonical_transaction, amount_cents: -1000, hcb_code: "HCB-000-1"),
          event:,
          fee: create(:fee, reason: :hack_club_fee),
        )
      }.to change { event.reload.total_fee_payments_v2_cents }.from(0).to(1000)
    end
  end

  describe "#parent_id" do
    it "cannot be cyclical" do
      event1, event2, event3 = create_list(:event, 3)

      # Set up 1 -> 2 -> 3
      event2.update!(parent_id: event1.id)
      event3.update!(parent_id: event2.id)

      event1.parent_id = event3.id
      expect(event1.valid?).to eq(false)
      expect(event1.errors[:parent]).to eq(["is cyclical"])
    end

    it "cannot exceed the maximum depth" do
      stub_const("Event::MAX_PARENT_DEPTH", 3)

      event1, event2, event3, event4 = create_list(:event, 4)

      # Set up 1 -> 2 -> 3
      event2.update!(parent_id: event1.id)
      event3.update!(parent_id: event2.id)

      event4.parent_id = event3.id
      expect(event4.valid?).to eq(false)
      expect(event4.errors[:parent]).to eq(["max depth exceeded"])
    end
  end

  describe "#forced_transparency?" do
    let_it_be(:public_parent) { create(:event, is_public: true) }
    let_it_be(:private_parent) { create(:event, is_public: false) }

    it "is true for an Argosy event under a transparent parent" do
      event = create(:event, parent: public_parent, plan_type: Event::Plan::Argosy2025)

      expect(event.forced_transparency?).to eq(true)
    end

    it "is false for an Argosy event under a non-transparent parent" do
      event = create(:event, parent: private_parent, plan_type: Event::Plan::Argosy2026)

      expect(event.forced_transparency?).to eq(false)
    end

    it "is false for an Argosy event with no parent" do
      event = create(:event, plan_type: Event::Plan::Argosy2026)

      expect(event.forced_transparency?).to eq(false)
    end

    it "is false for a non-Argosy event under a transparent parent" do
      event = create(:event, parent: public_parent, plan_type: Event::Plan::FeeWaived)

      expect(event.forced_transparency?).to eq(false)
    end
  end

  describe "transparency enforcement" do
    it "forces transparency on an Argosy event under a transparent parent" do
      parent = create(:event, is_public: true)
      event = create(:event, parent:, is_public: false, plan_type: Event::Plan::Argosy2025)

      expect(event.is_public).to eq(true)
    end

    it "leaves a non-Argosy event under a transparent parent alone" do
      parent = create(:event, is_public: true)
      event = create(:event, parent:, is_public: false)

      expect(event.is_public).to eq(false)
    end

    it "removes transparency from an event that is ineligible for it" do
      event = create(:event, is_public: true, plan_type: Event::Plan::SalaryAccount)

      expect(event.is_public).to eq(false)
      expect(event.is_indexable).to eq(false)
    end
  end

  describe "#ancestor_ids" do
    it "returns ids ordered from self to root" do
      root = create(:event)
      child = create(:event, parent: root)
      grandchild = create(:event, parent: child)

      expect(grandchild.ancestor_ids).to eq([grandchild.id, child.id, root.id])
    end

    it "uses the query cache and leaves other cached queries intact" do
      root = create(:event)
      child = create(:event, parent: root)

      queries = []
      callback = ->(*, payload) { queries << payload[:sql] unless payload[:cached] || payload[:name] == "SCHEMA" }

      ActiveRecord::Base.cache do
        Event.where(id: root.id).to_a
        child.ancestor_ids

        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          expect(child.ancestor_ids).to eq([child.id, root.id])
          Event.where(id: root.id).to_a
        end
      end

      expect(queries).to be_empty
    end
  end

  describe "#ancestors" do
    it "returns events ordered from self to root" do
      root = create(:event)
      child = create(:event, parent: root)
      grandchild = create(:event, parent: child)

      expect(grandchild.ancestors.to_a).to eq([grandchild, child, root])
    end
  end

  describe "#ancestor_organizer_positions" do
    it "returns positions on self and all ancestors" do
      root = create(:event)
      child = create(:event, parent: root)
      grandchild = create(:event, parent: child)

      op_root = create(:organizer_position, event: root)
      op_child = create(:organizer_position, event: child)
      op_grandchild = create(:organizer_position, event: grandchild)

      expect(grandchild.ancestor_organizer_positions).to match_array([op_grandchild, op_child, op_root])
    end
  end

  describe "#publicly_visible?" do
    {
      "transparent and approved"        => [{ is_public: true }, true],
      "private"                         => [{ is_public: false }, false],
      "in demo mode"                    => [{ is_public: true, demo_mode: true }, false],
      "pending"                         => [{ is_public: true, aasm_state: "pending" }, false],
      "unapproved (the old spend only)" => [{ is_public: true, aasm_state: "unapproved" }, false],
      "rejected"                        => [{ is_public: true, aasm_state: "rejected" }, false],
    }.each do |name, (attributes, expected)|
      it "is #{expected} for an organization that's #{name}, and the scope agrees", :aggregate_failures do
        event = create(:event, **attributes)

        expect(event.publicly_visible?).to be(expected)
        expect(Event.publicly_visible.exists?(event.id)).to be(expected)
      end
    end
  end

  describe "#visible_descendant_ids" do
    let_it_be(:root) { create(:event, is_public: true) }
    let_it_be(:transparent_child) { create(:event, parent: root, is_public: true) }
    let_it_be(:private_child) { create(:event, parent: root, is_public: false) }

    it "omits private descendants, and their subtrees, from a signed out visitor" do
      create(:event, parent: private_child, is_public: true)

      expect(root.visible_descendant_ids(nil)).to eq([transparent_child.id])
    end

    it "omits hidden descendants, and their subtrees, from a signed out visitor" do
      hidden_child = create(:event, parent: root, is_public: true, hidden_at: Time.current)
      create(:event, parent: hidden_child, is_public: true)

      expect(root.visible_descendant_ids(nil)).to eq([transparent_child.id])
    end

    it "omits descendants in demo mode or not approved, and their subtrees, from a signed out visitor" do
      demo_child = create(:event, :demo_mode, parent: root, is_public: true)
      create(:event, parent: demo_child, is_public: true)
      create(:event, parent: root, is_public: true, aasm_state: "unapproved")

      expect(root.visible_descendant_ids(nil)).to eq([transparent_child.id])
    end

    it "omits private descendants from a user with no organizer positions" do
      expect(root.visible_descendant_ids(create(:user))).to eq([transparent_child.id])
    end

    it "includes transparent events nested under transparent events" do
      grandchild = create(:event, parent: transparent_child, is_public: true)

      expect(root.visible_descendant_ids(nil)).to match_array([transparent_child.id, grandchild.id])
    end

    it "includes private descendants for an admin" do
      admin = create(:user, :make_admin)

      expect(root.visible_descendant_ids(admin)).to match_array([transparent_child.id, private_child.id])
    end

    it "includes private and hidden descendants for a reader on the root" do
      user = create(:user)
      create(:organizer_position, event: root, user:, role: :reader)
      hidden_child = create(:event, parent: root, is_public: true, hidden_at: Time.current)

      expect(root.visible_descendant_ids(user)).to match_array(
        [transparent_child.id, private_child.id, hidden_child.id]
      )
    end

    it "includes a private descendant, and its subtree, for a user who organizes only it" do
      user = create(:user)
      create(:organizer_position, event: private_child, user:, role: :reader)
      grandchild = create(:event, parent: private_child, is_public: false)

      expect(root.visible_descendant_ids(user)).to match_array(
        [transparent_child.id, private_child.id, grandchild.id]
      )
    end
  end

  # EventPolicy#sub_organizations? asks this whether the page has anything on
  # it, so it has to agree with #visible_descendant_ids about who sees what.
  # Each example below asserts both, so a rule that drifts apart in one of them
  # fails here.
  describe "#visible_subevents" do
    let_it_be(:root) { create(:event, is_public: true) }

    it "is empty for a signed out visitor when only a private subtree exists", :aggregate_failures do
      private_child = create(:event, parent: root, is_public: false)
      create(:event, parent: private_child, is_public: true)

      expect(root.visible_subevents(nil)).to be_empty
      expect(root.visible_descendant_ids(nil)).to be_empty
    end

    it "is empty for a signed out visitor when only a hidden subtree exists", :aggregate_failures do
      hidden_child = create(:event, parent: root, is_public: true, hidden_at: Time.current)
      create(:event, parent: hidden_child, is_public: true)

      expect(root.visible_subevents(nil)).to be_empty
      expect(root.visible_descendant_ids(nil)).to be_empty
    end

    it "is empty for a signed out visitor when the only sub-organization is in demo mode", :aggregate_failures do
      create(:event, :demo_mode, parent: root, is_public: true)

      expect(root.visible_subevents(nil)).to be_empty
      expect(root.visible_descendant_ids(nil)).to be_empty
    end

    it "is empty when the only sub-organization has been deleted", :aggregate_failures do
      create(:event, parent: root, is_public: true).destroy

      expect(root.visible_subevents(nil)).to be_empty
      expect(Event.where(id: root.visible_descendant_ids(nil))).to be_empty
    end

    it "is empty for a user with no organizer positions on a private roster" do
      create(:event, parent: root, is_public: false)

      expect(root.visible_subevents(create(:user))).to be_empty
    end

    it "returns the transparent sub-organizations" do
      transparent_child = create(:event, parent: root, is_public: true)
      create(:event, parent: root, is_public: false)

      expect(root.visible_subevents(nil)).to eq([transparent_child])
    end
  end

  # A row that opens must be one #visible_subevents would fill.
  describe "#expandable_subevent_ids" do
    let_it_be(:root) { create(:event, is_public: true) }
    let_it_be(:child) { create(:event, parent: root, is_public: true) }

    it "is empty when no sub-organization has sub-organizations of its own" do
      expect(root.expandable_subevent_ids(nil)).to be_empty
    end

    it "includes a sub-organization with a transparent sub-organization" do
      create(:event, parent: child, is_public: true)

      expect(root.expandable_subevent_ids(nil)).to eq(Set[child.id])
    end

    it "omits a sub-organization whose sub-organizations are all private" do
      create(:event, parent: child, is_public: false)

      expect(root.expandable_subevent_ids(nil)).to be_empty
    end

    it "omits a sub-organization whose sub-organizations are all hidden" do
      create(:event, parent: child, is_public: true, hidden_at: Time.current)

      expect(root.expandable_subevent_ids(nil)).to be_empty
    end

    it "omits a sub-organization whose sub-organizations are all in demo mode" do
      create(:event, :demo_mode, parent: child, is_public: true)

      expect(root.expandable_subevent_ids(nil)).to be_empty
    end

    it "includes private sub-organizations for an admin" do
      create(:event, parent: child, is_public: false)

      expect(root.expandable_subevent_ids(create(:user, :make_admin))).to eq(Set[child.id])
    end

    it "includes private sub-organizations for a reader on the root" do
      user = create(:user)
      create(:organizer_position, event: root, user:, role: :reader)
      create(:event, parent: child, is_public: false)

      expect(root.expandable_subevent_ids(user)).to eq(Set[child.id])
    end

    it "includes a private sub-organization the viewer organizes, along with its subtree" do
      user = create(:user)
      private_child = create(:event, parent: root, is_public: false)
      create(:organizer_position, event: private_child, user:, role: :reader)
      create(:event, parent: private_child, is_public: false)

      expect(root.expandable_subevent_ids(user)).to eq(Set[private_child.id])
    end

    it "ignores sub-organizations the viewer cannot see at all" do
      private_child = create(:event, parent: root, is_public: false)
      create(:event, parent: private_child, is_public: true)

      expect(root.expandable_subevent_ids(nil)).to be_empty
    end
  end

  describe "#plan" do
    it "uses the parent event's subevent plan by default" do
      parent = create(:event)
      parent.config.update!(subevent_plan: Event::Plan::HackClubAffiliate.name)
      child = create(:event, plan_type: nil, parent:)
      expect(child.plan).to be_instance_of(Event::Plan::HackClubAffiliate)
    end

    it "uses the parent's plan if a subevent plan isn't set" do
      parent = create(:event, plan_type: Event::Plan::HackClubAffiliate)
      child = create(:event, plan_type: nil, parent:)

      expect(child.plan).to be_instance_of(Event::Plan::HackClubAffiliate)
    end

    it "uses the standard plan as a fallback" do
      parent = create(:event)
      parent.plans.destroy_all
      child = create(:event, plan_type: nil, parent:)

      expect(child.plan).to be_instance_of(Event::Plan::Standard)
    end
  end

  describe "ledger association" do
    it "automatically creates a primary ledger after creation" do
      event = create(:event)

      expect(event.ledger).to be_present
      expect(event.ledger.primary?).to be true
      expect(event.ledger.event).to eq(event)
    end

    it "has a primary ledger association" do
      event = create(:event)

      expect(event).to respond_to(:ledger)
      expect(event.ledger).to be_a(Ledger)
    end
  end

  describe "#contract_pending_signature" do
    let(:event) { create(:event) }

    before do
      allow(User).to receive(:system_user).and_return(create(:user, email: User::SYSTEM_USER_EMAIL))
    end

    def build_contract
      invite = create(:organizer_position_invite, event:, user: create(:user))

      Contract::FiscalSponsorship.create!(contractable: invite, include_videos: false)
    end

    it "returns a contract that still needs signing" do
      contract = build_contract

      expect(event.contract_pending_signature).to eq contract
    end

    it "returns nothing once the contract is signed" do
      build_contract.update_column(:aasm_state, "signed")

      expect(event.contract_pending_signature).to be_nil
    end

    # The inactive organization banner keys off this, so a voided contract must
    # not leave an organization being told to sign something that no longer exists.
    it "returns nothing once the contract is voided" do
      build_contract.update_column(:aasm_state, "voided")

      expect(event.contract_pending_signature).to be_nil
    end

    it "returns the oldest of several open contracts" do
      first = build_contract
      build_contract

      expect(event.contract_pending_signature).to eq first
    end
  end

  describe "image validations" do
    let(:event) { create(:event) }

    def legacy_blob
      ActiveStorage::Blob.create_and_upload!(io: StringIO.new("RIFF....WEBP"), filename: "logo.webp", content_type: "image/webp", identify: false)
    end

    it "lets an organization with an image of a type that's no longer accepted change other settings" do
      # Attached the way it was before the type was restricted: without validating
      ActiveStorage::Attachment.create!(name: "logo", record: event, blob: legacy_blob)
      event.reload

      expect(event.update(donation_page_message: "Thanks for supporting us!")).to be(true)
      expect(event.reload.donation_page_message).to eq("Thanks for supporting us!")
    end

    it "still rejects a newly uploaded image of the wrong type" do
      event.logo.attach(legacy_blob)

      expect(event).not_to be_valid
      expect(event.errors[:logo]).to be_present
    end
  end

  describe "length limits" do
    limits = { name: 255, description: 5_000, public_message: 5_000, address: 1_000, website: 2_000 }

    limits.each do |attribute, maximum|
      it "allows up to #{maximum} characters in #{attribute}" do
        event = create(:event)
        start = attribute == :website ? "https://example.com/" : "a"

        event.public_send(:"#{attribute}=", start.ljust(maximum, "a"))
        expect(event).to be_valid

        event.public_send(:"#{attribute}=", start.ljust(maximum + 1, "a"))
        expect(event).not_to be_valid
        expect(event.errors[attribute]).to eq(["is too long (maximum is #{maximum} characters)"])
      end
    end

    it "lets an organization with longer values change other settings" do
      event = create(:event)
      event.update_columns(limits.to_h { |attribute, maximum| [attribute, (attribute == :website ? "https://example.com/" : "a").ljust(maximum + 1, "a")] })

      expect(event.reload.update(donation_page_message: "Thanks for supporting us!")).to be(true)
    end
  end

  describe "description validation" do
    it "requires a description when an app-backed event is created" do
      event = build(:event, description: nil)
      event.application = build(:event_application, description: "Run the best hackathon")

      expect(event).not_to be_valid
      expect(event.errors[:description]).to be_present
    end

    it "allows a blank description without an application" do
      expect(create(:event, description: nil)).to be_valid
    end

    it "allows an app-backed event with a legacy blank description to save unrelated fields" do
      event = create(:event, description: nil)
      create(:event_application, event:, description: "Run the best hackathon")

      event.name = "Renamed"

      expect(event).to be_valid
    end

    it "blocks clearing an existing description on an app-backed event" do
      event = create(:event, description: "Run the best hackathon")
      create(:event_application, event:, description: "Run the best hackathon")

      event.description = ""

      expect(event).not_to be_valid
      expect(event.errors[:description]).to be_present
    end
  end
  describe "#statement_descriptor" do
    it "uses the name when it's short enough" do
      event = build(:event, name: "Hack Club")

      expect(event.statement_descriptor).to eq("HCB* Hack Club")
    end

    it "uses the nickname for a long name" do
      event = build(:event, name: "Hack Club Assemble 2026 Hackathon", short_name: "Assemble")

      expect(event.statement_descriptor).to eq("HCB* Assemble")
    end

    it "truncates a long name without a nickname" do
      event = build(:event, name: "Hack Club Assemble 2026 Hackathon")

      expect(event.statement_descriptor).to eq("HCB* Hack Club Assemb")
    end

    it "drops characters Stripe doesn't allow" do
      event = build(:event, name: "Café's Club!")

      expect(event.statement_descriptor).to eq("HCB* Cafes Club")
    end
  end

  describe "donation header image position" do
    def header_image
      { io: File.open(Rails.root.join("spec/fixtures/files/receipt.png")), filename: "header.png", content_type: "image/png" }
    end

    it "starts a new image centered" do
      event = create(:event, donation_header_image_focal_x: 10, donation_header_image_focal_y: 90, donation_header_image_zoom: 3)

      event.update!(donation_header_image: header_image)

      expect(event.reload).to have_attributes(donation_header_image_focal_x: 50, donation_header_image_focal_y: 50, donation_header_image_zoom: 1)
    end

    it "keeps a position chosen along with the new image and resets unspecified axes" do
      event = create(:event, donation_header_image_focal_x: 10, donation_header_image_focal_y: 90, donation_header_image_zoom: 3)

      event.update!(donation_header_image: header_image, donation_header_image_focal_y: 25)

      expect(event.reload).to have_attributes(donation_header_image_focal_x: 50, donation_header_image_focal_y: 25, donation_header_image_zoom: 1)
    end

    it "keeps an explicitly submitted crop value even when it matches the previous banner's value" do
      event = create(:event, donation_header_image_focal_x: 10, donation_header_image_focal_y: 90, donation_header_image_zoom: 1.5)

      event.update!(donation_header_image: header_image, donation_header_image_focal_x: 10, donation_header_image_zoom: 1.5)

      expect(event.reload).to have_attributes(donation_header_image_focal_x: 10, donation_header_image_focal_y: 50, donation_header_image_zoom: 1.5)
    end

    it "keeps the position when something else changes" do
      event = create(:event, donation_header_image_focal_x: 10, donation_header_image_zoom: 3)

      event.update!(donation_page_message: "Please give!")

      expect(event.reload).to have_attributes(donation_header_image_focal_x: 10, donation_header_image_zoom: 3)
    end
  end

  describe "#wire_fee_waived?" do
    let(:plan_type) { Event::Plan::Standard }
    let(:event) { create(:event, plan_type:) }

    def raise_money(cents)
      tx = create(:canonical_transaction, amount_cents: cents)
      create(:canonical_event_mapping, canonical_transaction: tx, event:)
    end

    it "is false when the organization has raised under $50,000 in the past year" do
      raise_money(49_999_00)

      expect(event.wire_fee_waived?).to be false
    end

    it "is true when the organization has raised over $50,000 in the past year" do
      raise_money(50_001_00)

      expect(event.wire_fee_waived?).to be true
    end

    context "with a Hack Club project" do
      let(:plan_type) { Event::Plan::HackClubHQ }

      it "is false however much the organization has raised" do
        raise_money(50_001_00)

        expect(event.wire_fee_waived?).to be false
      end

      it "still exempts the organization from the wire minimum" do
        expect(event.minimum_wire_amount_cents).to eq 100
      end
    end
  end

  describe "#point_of_contact_history", versioning: true do
    it "lists previous points of contact in the same order as the reified versions" do
      first, second, third = create_list(:user, 3, access_level: :admin)
      event = create(:event, point_of_contact: nil)
      [first, second, nil, first, third].each { |poc| event.update!(point_of_contact: poc) }
      event.update!(name: "Renamed")

      expected = event.versions.filter_map { |v| v.changeset["point_of_contact_id"].presence }
                      .filter_map { |(old_id, _new_id)| User.find_by(id: old_id) }

      expect(Event.find(event.id).point_of_contact_history).to eq(expected)
      expect(expected).to eq([first, second, first])
    end
  end
end
