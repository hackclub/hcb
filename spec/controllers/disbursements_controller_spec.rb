# frozen_string_literal: true

require "rails_helper"

RSpec.describe DisbursementsController do
  include SessionSupport
  render_views

  describe "#create" do
    it "creates a disbursement" do
      sender = create(:user)
      source_event = create(:event, :with_positive_balance)
      create(:organizer_position, user: sender, event: source_event)

      destination_event = create(:event)
      create(:organizer_position, user: sender, event: destination_event)

      create_session(sender, verified: true)

      expect do
        post(
          :create,
          params: {
            disbursement: {
              name: "Boba Drops",
              source_event_id: source_event.public_id,
              event_id: destination_event.public_id,
              amount: "123.45",
              transfer_type: "transfer"
            }
          }
        )
      end.to change(Disbursement, :count).by(1)

      expect(flash[:success]).to eq("Transfer requested.")
      expect(response).to redirect_to(event_transfers_path(source_event))

      disbursement = Disbursement.last
      expect(disbursement.name).to eq("Boba Drops")
      expect(disbursement.amount).to eq(123_45)
      expect(disbursement.source_event).to eq(source_event)
      expect(disbursement.destination_event).to eq(destination_event)
    end

    it "allows sending to a public organization the user doesn't manage, pending review" do
      sender = create(:user)
      source_event = create(:event, :with_positive_balance, organizers: [sender])
      destination_event = create(:event, is_public: true, is_indexable: true)
      create_session(sender, verified: true)

      expect do
        post(:create, params: { disbursement: { name: "Claude", source_event_id: source_event.public_id, event_id: destination_event.public_id, amount: "40", transfer_type: "transfer" } })
      end.to change(Disbursement, :count).by(1)

      expect(Disbursement.last.aasm_state).to eq("reviewing")
    end

    it "allows sending to an unlisted transparent organization the user doesn't manage, pending review" do
      sender = create(:user)
      source_event = create(:event, :with_positive_balance, organizers: [sender])
      destination_event = create(:event, is_public: true, is_indexable: false)
      create_session(sender, verified: true)

      expect do
        post(:create, params: { disbursement: { name: "Claude", source_event_id: source_event.public_id, event_id: destination_event.slug, amount: "40", transfer_type: "transfer" } })
      end.to change(Disbursement, :count).by(1)

      expect(Disbursement.last.aasm_state).to eq("reviewing")
    end

    it "only fronts transfers into organizations the user manages" do
      sender = create(:user)
      source_event = create(:event, :with_positive_balance, organizers: [sender], plan_type: Event::Plan::HackClubAffiliate)
      own_event = create(:event, organizers: [sender])
      readable_event = create(:event)
      create(:organizer_position, user: sender, event: readable_event, role: :reader)
      public_event = create(:event)
      create_session(sender, verified: true)

      post(:create, params: { disbursement: { name: "Own", source_event_id: source_event.public_id, event_id: own_event.public_id, amount: "40", transfer_type: "transfer" } })
      expect(Disbursement.last.canonical_pending_transactions.map(&:fronted)).to eq([true, true])

      post(:create, params: { disbursement: { name: "Readable", source_event_id: source_event.public_id, event_id: readable_event.public_id, amount: "40", transfer_type: "transfer" } })
      expect(Disbursement.last.canonical_pending_transactions.map(&:fronted)).to eq([false, false])

      post(:create, params: { disbursement: { name: "Public", source_event_id: source_event.public_id, event_id: public_event.public_id, amount: "40", transfer_type: "transfer" } })
      expect(Disbursement.last.canonical_pending_transactions.map(&:fronted)).to eq([false, false])
    end

    it "rejects sending to a financially frozen organization the user doesn't manage" do
      sender = create(:user)
      source_event = create(:event, :with_positive_balance, organizers: [sender])
      destination_event = create(:event, financially_frozen: true)
      create_session(sender, verified: true)

      expect do
        post(:create, params: { disbursement: { name: "Claude", source_event_id: source_event.public_id, event_id: destination_event.public_id, amount: "40", transfer_type: "transfer" } })
      end.not_to change(Disbursement, :count)

      expect(flash[:error]).to eq("You are not authorized to perform this action.")
    end

    it "rejects a transfer without a source organization" do
      sender = create(:user)
      destination_event = create(:event)
      create_session(sender, verified: true)

      expect do
        post(:create, params: { disbursement: { name: "Claude", event_id: destination_event.public_id, amount: "40", transfer_type: "transfer" } })
      end.not_to change(Disbursement, :count)

      expect(flash[:error]).to eq("You are not authorized to perform this action.")
    end

    it "keeps the form filled in when the transfer can't be created" do
      sender = create(:user)
      source_event = create(:event, organizers: [sender])
      destination_event = create(:event)
      create_session(sender, verified: true)

      expect do
        post(:create, params: { disbursement: { name: "Claude", source_event_id: source_event.public_id, event_id: destination_event.public_id, amount: "40", transfer_type: "transfer" } })
      end.not_to change(Disbursement, :count)

      expect(response).to have_http_status(:unprocessable_content)
      expect(flash.now[:error]).to eq("You don't have enough money to make this disbursement.")
      expect(response.body).to include('value="Claude"', 'value="40.0"', destination_event.public_id)
    end

    it "rejects sending to a private organization the user doesn't manage" do
      sender = create(:user)
      source_event = create(:event, :with_positive_balance, organizers: [sender])
      destination_event = create(:event, is_public: false)
      create_session(sender, verified: true)

      expect do
        post(:create, params: { disbursement: { name: "Claude", source_event_id: source_event.public_id, event_id: destination_event.public_id, amount: "40", transfer_type: "transfer" } })
      end.not_to change(Disbursement, :count)

      expect(flash[:error]).to eq("You are not authorized to perform this action.")
    end

    it "allows transaction categories to be set by admins" do
      sender = create(:user, :make_admin)
      create(:governance_admin_transfer_limit, user: sender)
      source_event = create(:event, :with_positive_balance)
      create(:organizer_position, user: sender, event: source_event)

      destination_event = create(:event)

      create_session(sender, verified: true)

      expect do
        post(
          :create,
          params: {
            disbursement: {
              name: "Boba Drops",
              source_event_id: source_event.public_id,
              event_id: destination_event.public_id,
              amount: "123.45",
              transfer_type: "transfer",
              source_transaction_category_slug: "donations",
              destination_transaction_category_slug: "fundraising",
            }
          }
        )
      end.to change(Disbursement, :count).by(1)

      expect(flash[:success]).to eq("Transfer requested.")
      expect(response).to redirect_to(disbursements_admin_index_path)

      disbursement = Disbursement.last
      expect(disbursement.name).to eq("Boba Drops")
      expect(disbursement.amount).to eq(123_45)
      expect(disbursement.source_event).to eq(source_event)
      expect(disbursement.destination_event).to eq(destination_event)
      expect(disbursement.source_transaction_category.slug).to eq("donations")
      expect(disbursement.destination_transaction_category.slug).to eq("fundraising")
    end
  end

  # Organizers pick a payment's category, but plain transfers stay categorized for them (#15894).
  describe "#create with a category from an organizer" do
    let_it_be(:sender) { create(:user) }
    let_it_be(:source_event) { create(:event, :with_positive_balance, organizers: [sender]) }
    let_it_be(:destination_event) { create(:event, organizers: [sender]) }

    before { create_session(sender, verified: true) }

    def send_transfer(**options)
      post(:create, params: { disbursement: { name: "Boba Drops", source_event_id: source_event.public_id, event_id: destination_event.public_id, amount: "10", **options } })
    end

    it "categorizes both sides of a payment" do
      send_transfer(transfer_type: "payment", payment_category_slug: "food-fun")

      disbursement = Disbursement.last
      expect(disbursement).to be_transfer_type_payment
      expect(disbursement.source_transaction_category.slug).to eq("food-fun")
      expect(disbursement.destination_transaction_category.slug).to eq("food-fun")

      # Manual, so an automatic categorization can't overwrite the organizer's choice; settling copies it to the settled transactions.
      [disbursement.raw_pending_outgoing_disbursement_transaction, disbursement.raw_pending_incoming_disbursement_transaction].each do |raw|
        expect(raw.canonical_pending_transaction.category_mapping).to have_attributes(category: have_attributes(slug: "food-fun"), assignment_strategy: "manual")
      end
    end

    # A payment's category must not leak onto a plain transfer, which is always an internal transfer (#15894).
    it "ignores a payment category on a plain transfer" do
      send_transfer(transfer_type: "transfer", payment_category_slug: "food-fun")

      disbursement = Disbursement.last
      expect(disbursement.source_transaction_category.slug).to eq("internal-transfer")
      expect(disbursement.destination_transaction_category.slug).to eq("internal-transfer")
    end
  end

  describe "#set_transaction_categories" do
    it "allows categories to be set by admins" do
      admin = create(:user, :make_admin)
      disbursement = create(:disbursement)

      create_session(admin, verified: true)

      post(
        :set_transaction_categories,
        params: {
          disbursement_id: disbursement.id,
          disbursement: {
            source_transaction_category_slug: "donations",
            destination_transaction_category_slug: "fundraising",
          }
        },
        format: :html
      )

      expect(response).to redirect_to(disbursement_path(disbursement))

      disbursement.reload
      expect(disbursement.source_transaction_category.slug).to eq("donations")
      expect(disbursement.destination_transaction_category.slug).to eq("fundraising")
    end

    it "clears the categories if the param is blank" do
      admin = create(:user, :make_admin)
      disbursement = create(
        :disbursement,
        source_transaction_category: TransactionCategory.find_or_create_by!(slug: "donations"),
        destination_transaction_category: TransactionCategory.find_or_create_by!(slug: "fundraising"),
      )

      create_session(admin, verified: true)

      post(
        :set_transaction_categories,
        params: {
          disbursement_id: disbursement.id,
          disbursement: {
            source_transaction_category_slug: "",
            destination_transaction_category_slug: "",
          }
        },
        format: :html
      )

      expect(response).to redirect_to(disbursement_path(disbursement))

      disbursement.reload
      expect(disbursement.source_transaction_category).to be_nil
      expect(disbursement.destination_transaction_category).to be_nil
    end

    it "allows one category to be set without affecting the other" do
      admin = create(:user, :make_admin)
      disbursement = create(
        :disbursement,
        source_transaction_category: TransactionCategory.find_or_create_by!(slug: "donations"),
        destination_transaction_category: TransactionCategory.find_or_create_by!(slug: "fundraising"),
      )

      create_session(admin, verified: true)

      post(
        :set_transaction_categories,
        params: {
          disbursement_id: disbursement.id,
          disbursement: {
            destination_transaction_category_slug: "rent",
          }
        },
        format: :html
      )

      expect(response).to redirect_to(disbursement_path(disbursement))

      disbursement.reload
      expect(disbursement.source_transaction_category.slug).to eq("donations")
      expect(disbursement.destination_transaction_category.slug).to eq("rent")
    end

    it "sets a repayment transfer's category on both sides and the expense it repaid", versioning: true do
      expense = create(:canonical_transaction, event: create(:event), amount_cents: -100_00, category_slug: "food-fun")
      requestor = create(:user)
      source_event = create(:event, :with_positive_balance)
      create(:organizer_position, event: source_event, user: requestor)
      disbursement = DisbursementService::Create.new(
        name: "Repayment", amount: "100.00", requested_by_id: requestor.id,
        source_event_id: source_event.id, destination_event_id: expense.event.id,
        transfer_type: "repayment", repaid_ledger_item_id: expense.ledger_item.id
      ).run
      create_session(create(:user, :make_admin), verified: true)

      expect {
        post(:set_transaction_categories, params: { disbursement_id: disbursement.id, disbursement: { destination_transaction_category_slug: "rent" } }, format: :html)
      }.to change { disbursement.versions.count }.by(1)

      disbursement.reload
      expect(disbursement.source_transaction_category.slug).to eq("rent")
      expect(disbursement.destination_transaction_category.slug).to eq("rent")
      expect(disbursement.canonical_pending_transactions.map { |cpt| cpt.category.slug }).to eq(["rent", "rent"])
      expect(expense.reload.category.slug).to eq("rent")
    end
  end

  describe "#new" do
    it "opens a prefilled link to a public organization the user doesn't manage" do
      sender = create(:user)
      create(:event, organizers: [sender])
      destination_event = create(:event, name: "Claude Clearinghouse")
      create_session(sender, verified: true)

      get(:new, params: { event_id: destination_event.slug, amount: "4000", message: "Claude — October 2026" })

      expect(response).to have_http_status(:ok)
      expect(response.body).to include('value="Claude — October 2026"', 'value="40.0"', destination_event.public_id)
    end

    it "rejects a prefilled private destination the user doesn't manage" do
      sender = create(:user)
      source_event = create(:event, organizers: [sender])
      destination_event = create(:event, is_public: false)
      create_session(sender, verified: true)

      get(:new, params: { source_event_id: source_event.slug, event_id: destination_event.slug })

      expect(response).to redirect_to(root_path)
      expect(flash[:error]).to eq("You are not authorized to perform this action.")
    end

    {
      "shows auditors the admin options grayed out" => [{ access_level: :auditor }, true],
      "lets admins set the admin options"           => [{ access_level: :admin }, false],
    }.each do |description, (attributes, disabled)|
      it description do
        create_session(create(:user, **attributes), verified: true)

        get(:new)

        page = Nokogiri::HTML(response.body)
        fields = [
          'input[type="checkbox"][name="disbursement[should_charge_fee]"]',
          'select[name="disbursement[source_transaction_category_slug]"]',
          'select[name="disbursement[destination_transaction_category_slug]"]',
          'select[name="disbursement[scheduled_on(1i)]"]'
        ].map { |selector| page.at_css(selector) }
        expect(fields).to all(be_present)
        expect(fields.map { |field| field.key?("disabled") }).to all(eq(disabled))
      end
    end
  end

  describe "#event_search" do
    it "suggests an unlisted transparent organization the user is a member of, without a query" do
      member = create(:user)
      # Named so it can't match the "Claude" search below, as a random name could
      source_event = create(:event, name: "Hackworth Robotics", organizers: [member])
      destination_event = create(:event, name: "Claude Unlisted", is_indexable: false)
      create(:organizer_position, user: member, event: destination_event, role: :member)
      create(:event, name: "Claude Private Member", is_public: false).tap do |e|
        create(:organizer_position, user: member, event: e, role: :member)
      end
      create_session(member, verified: true)

      get(:event_search, format: :json)
      expect(JSON.parse(response.body).map { |o| o["value"] }).to contain_exactly(source_event.public_id, destination_event.public_id)

      get(:event_search, params: { q: "Claude" }, format: :json)
      expect(JSON.parse(response.body).map { |o| o["value"] }).to eq([destination_event.public_id])

      # Sources are still limited to organizations the user manages.
      get(:event_search, params: { sending: true }, format: :json)
      expect(JSON.parse(response.body).map { |o| o["value"] }).to eq([source_event.public_id])
    end

    it "lists public organizations as destinations but hides private, unlisted and demo ones" do
      user = create(:user)
      # Named so it can't match the "Claude" search below, as a random name could
      create(:event, name: "Hackworth Robotics", organizers: [user])
      public_event = create(:event, name: "Claude Clearinghouse")
      create(:event, name: "Claude Private", is_public: false)
      create(:event, name: "Claude Unlisted", is_indexable: false)
      create(:event, name: "Claude Demo", demo_mode: true)
      create_session(user, verified: true)

      get(:event_search, params: { q: "Claude" }, format: :json)
      expect(JSON.parse(response.body).map { |o| o["value"] }).to eq([public_event.public_id])

      get(:event_search, params: { q: "Claude", sending: true }, format: :json)
      expect(JSON.parse(response.body)).to be_empty
    end

    it "hides financially frozen organizations" do
      user = create(:user)
      create(:event, name: "Claude Frozen", financially_frozen: true)
      create(:event, name: "Claude Frozen Unlisted", slug: "claude-frozen-unlisted", is_indexable: false, financially_frozen: true)
      create_session(user, verified: true)

      get(:event_search, params: { q: "Claude" }, format: :json)
      expect(JSON.parse(response.body)).to be_empty

      get(:event_search, params: { q: "claude-frozen-unlisted" }, format: :json)
      expect(JSON.parse(response.body)).to be_empty
    end

    it "only shows balances for the user's own organizations" do
      user = create(:user)
      own_event = create(:event, name: "Claude Budget", organizers: [user])
      public_event = create(:event, name: "Claude Clearinghouse")
      create_session(user, verified: true)

      get(:event_search, params: { q: "Claude" }, format: :json)
      sublabels = JSON.parse(response.body).to_h { |o| [o["value"], o["sublabel"]] }
      expect(sublabels[own_event.public_id]).to be_present
      expect(sublabels[public_event.public_id]).to be_nil
    end

    it "treats a non-string query as text" do
      user = create(:user)
      create_session(user, verified: true)

      get(:event_search, params: { q: ["Claude"] }, format: :json)
      expect(response).to have_http_status(:ok)
    end

    it "only lists the user's own organizations before they search" do
      user = create(:user)
      own_event = create(:event, organizers: [user])
      create(:event, name: "Claude Clearinghouse")
      create_session(user, verified: true)

      get(:event_search, format: :json)
      expect(JSON.parse(response.body).map { |o| o["value"] }).to eq([own_event.public_id])
    end

    it "finds an unlisted transparent organization by its exact slug, but not a private one" do
      user = create(:user)
      create_session(user, verified: true)
      unlisted_event = create(:event, name: "Claude Unlisted", is_indexable: false)
      private_event = create(:event, name: "Claude Private", is_public: false)

      get(:event_search, params: { q: unlisted_event.slug }, format: :json)
      expect(JSON.parse(response.body).map { |o| o["value"] }).to eq([unlisted_event.public_id])

      get(:event_search, params: { q: unlisted_event.slug.first(8) }, format: :json)
      expect(JSON.parse(response.body)).to be_empty

      get(:event_search, params: { q: private_event.slug }, format: :json)
      expect(JSON.parse(response.body)).to be_empty
    end

    it "ranks the user's own organizations above other prefix matches" do
      user = create(:user)
      own_event = create(:event, name: "My Claude Budget", organizers: [user])
      public_event = create(:event, name: "Claude Clearinghouse")
      create_session(user, verified: true)

      get(:event_search, params: { q: "Claude" }, format: :json)
      expect(JSON.parse(response.body).map { |o| o["value"] }).to eq([own_event.public_id, public_event.public_id])
    end

    it "ranks the exact match first even when substring matches would trim it" do
      admin = create(:user, :make_admin)
      create_session(admin, verified: true)

      create(:event, name: "ysws - aaa")
      create(:event, name: "ysws - bbb")
      create(:event, name: "ysws - ccc")
      exact = create(:event, name: "ysws")

      get(:event_search, params: { q: "ysws" }, format: :json)

      expect(response).to have_http_status(:ok)
      expect(JSON.parse(response.body).first["value"]).to eq(exact.public_id)
    end

    # Organizers use this picker too, and event IDs are for admins only.
    it "never shows a non-admin the ID" do
      user = create(:user)
      event = create(:event, name: "ysws")
      create(:organizer_position, user:, event:)
      create_session(user, verified: true)

      get(:event_search, params: { q: "ysws" }, format: :json)

      option = JSON.parse(response.body).find { |o| o["value"] == event.public_id }
      expect(option).to include("label" => "ysws", "badge" => nil)
    end

    it "paginates results without overlap across pages" do
      stub_const("ComboboxSearchable::PAGE_SIZE", 2)
      admin = create(:user, :make_admin)
      create_session(admin, verified: true)

      3.times { |i| create(:event, name: "ysws #{i}") }

      get(:event_search, params: { q: "ysws", page: 1 }, format: :json)
      page1 = JSON.parse(response.body).map { |o| o["value"] }
      get(:event_search, params: { q: "ysws", page: 2 }, format: :json)
      page2 = JSON.parse(response.body).map { |o| o["value"] }

      expect(page1.size).to eq(2)
      expect(page2.size).to eq(1)
      expect(page1 & page2).to be_empty
    end

    it "clamps non-positive page numbers to the first page" do
      stub_const("ComboboxSearchable::PAGE_SIZE", 2)
      admin = create(:user, :make_admin)
      create_session(admin, verified: true)

      3.times { |i| create(:event, name: "ysws #{i}") }

      get(:event_search, params: { q: "ysws", page: 0 }, format: :json)
      expect(JSON.parse(response.body).size).to eq(2)
    end
  end

  describe "#show" do
    it "renders and resolves the comment thread HcbCode via the outgoing hcb_code" do
      auditor = create(:user, :make_auditor)
      disbursement = create(:disbursement)

      create_session(auditor, verified: true)

      get(:show, params: { id: disbursement.id })

      expect(response).to have_http_status(:ok)
      # The show action find-or-creates the comment thread's HcbCode from the
      # outgoing hcb_code (the legacy `hcb_code` alias was removed).
      expect(HcbCode.exists?(hcb_code: disbursement.outgoing_hcb_code)).to be(true)
    end
  end

  describe "#mark_fulfilled" do
    let(:admin) { create(:user, :make_admin) }

    before { create_session(admin, verified: true) }

    it "marks a pending transfer as in transit" do
      disbursement = create(:disbursement, :pending)

      post :mark_fulfilled, params: { disbursement_id: disbursement.id }

      expect(flash[:success]).to eq("Disbursement marked as fulfilled")
      expect(response).to redirect_to(disbursements_admin_index_path)
      expect(disbursement.reload).to be_in_transit
    end

    it "explains why a transfer that's no longer pending can't be" do
      disbursement = create(:disbursement, :rejected)

      post :mark_fulfilled, params: { disbursement_id: disbursement.id }

      expect(flash[:error]).to eq("This transfer can't be marked as fulfilled: it is rejected.")
      expect(response).to redirect_to(disbursement_path(disbursement))
      expect(disbursement.reload).to be_rejected
    end
  end

  describe "one of a repayment split's transfers" do
    let(:event) { create(:event) }
    let(:sender) { create(:event) }
    let(:member) { create(:user) }
    let(:admin) { create(:user, :make_admin) }
    let(:transfer) { create(:disbursement, :deposited, source_event: sender, event:, amount: 150_00) }
    let!(:split) do
      create(:organizer_position, user: member, event:, role: :member)
      create(:organizer_position, user: member, event: sender, role: :member)
      income = create(:canonical_transaction, event:, amount_cents: 150_00).ledger_item
      income.update_columns(linked_object_type: "Disbursement::Incoming", linked_object_id: transfer.id)
      expense = create(:canonical_transaction, event:, amount_cents: -100_00).ledger_item
      RepaymentService::Split.new(ledger_item: income.reload, amounts_by_hashid: { expense.reload.hashid => "100.00" }, created_by: member).run
    end

    def states = split.disbursements.reload.map(&:aasm_state)

    before { create_session(admin, verified: true) }

    it "cancels them all together" do
      PublicActivity.with_tracking { post(:cancel, params: { disbursement_id: split.repayments.sole.id }) }

      expect(response).to redirect_to(hcb_code_path(split.repayments.sole.local_hcb_code))
      expect(flash[:error]).to be_nil
      expect(states).to all(eq("rejected"))
      expect(split.reload).to be_canceled
      expect(PublicActivity::Activity.where(key: "disbursement.rejected").map(&:owner)).to eq([admin] * 3)
    end

    it "explains why it can't be canceled once another has been sent" do
      split.reversal.mark_in_transit!

      post :cancel, params: { disbursement_id: split.repayments.sole.id }

      expect(response).to redirect_to(hcb_code_path(split.repayments.sole.local_hcb_code))
      expect(flash[:error]).to eq("These transfers are rejected together, and some of them have already been sent.")
      expect(states).to contain_exactly("in_transit", "pending", "pending")
      expect(split.reload).not_to be_canceled
    end

    it "can be marked as fulfilled while pending" do
      post :mark_fulfilled, params: { disbursement_id: split.remainder.id }

      expect(flash[:success]).to eq("Disbursement marked as fulfilled")
      expect(response).to redirect_to(disbursements_admin_index_path(pending: 1))
      expect(states).to contain_exactly("in_transit", "pending", "pending")
    end

    it "isn't marked as fulfilled from a page loaded before the split was rejected" do
      stale = Disbursement.find(split.remainder.id)
      allow(Disbursement).to receive(:find).and_call_original
      allow(Disbursement).to receive(:find).with(stale.id.to_s).and_return(stale)
      Disbursement.find(split.reversal.id).mark_rejected!(admin)
      expect(stale).to be_pending

      post :mark_fulfilled, params: { disbursement_id: stale.id }

      expect(flash[:success]).to be_nil
      expect(flash[:error]).to eq("This transfer can't be marked as fulfilled: it is rejected.")
      expect(response).to redirect_to(disbursement_path(stale))
      expect(states).to all(eq("rejected"))
    end

    it "takes the split's lock and then the transfer's before marking it as fulfilled" do
      locked = []
      callback = ->(*, payload) { locked << payload[:sql] if payload[:sql].include?("FOR UPDATE") }

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        post :mark_fulfilled, params: { disbursement_id: split.remainder.id }
      end

      expect(locked.first).to include(%("repayment_splits"))
      expect(locked.second).to include(%("disbursements"))
    end

    it "rejects them all together" do
      post :reject, params: { disbursement_id: split.remainder.id }

      expect(flash[:success]).to eq("Disbursement rejected")
      expect(states).to all(eq("rejected"))
      expect(split.disbursements.reload.map(&:fulfilled_by)).to all(eq(admin))
    end

    it "explains why it can't be rejected once another has been sent" do
      split.reversal.mark_in_transit!

      post :reject, params: { disbursement_id: split.remainder.id }

      expect(response).to redirect_to(disbursement_path(split.remainder))
      expect(flash[:error]).to eq("These transfers are rejected together, and some of them have already been sent.")
      expect(states).to contain_exactly("in_transit", "pending", "pending")
    end
  end

  describe "repayments" do
    let_it_be(:sender) { create(:user) }
    let_it_be(:source_event) { create(:event, :with_positive_balance) }
    let_it_be(:destination_event) { create(:event, is_public: false) }
    let_it_be(:expense) { create(:canonical_transaction, event: destination_event, amount_cents: -100_00, memo: "Pizza", category_slug: "food-fun") }

    before do
      create(:organizer_position, user: sender, event: source_event)
      create(:organizer_position, user: sender, event: destination_event)
      create_session(sender, verified: true)
    end

    it "creates a repayment for the picked transaction" do
      post(:create, params: {
             disbursement: {
               name: "Paying back pizza",
               source_event_id: source_event.public_id,
               event_id: destination_event.public_id,
               amount: "100.00",
               transfer_type: "repayment",
               repaid_ledger_item_ids: [expense.ledger_item.hashid]
             }
           })

      disbursement = Disbursement.last
      expect(disbursement).to be_transfer_type_repayment
      expect(disbursement.repaid_ledger_item).to eq(expense.ledger_item)
      expect(disbursement.source_transaction_category.slug).to eq("food-fun")
    end

    it "repays what's left of a partly repaid transaction, and lists it with that amount" do
      income = create(:canonical_transaction, event: destination_event, amount_cents: 60_00)
      Repayment.create!(repaying_ledger_item: income.ledger_item, repaid_ledger_item: expense.ledger_item, amount_cents: 60_00, created_by: sender)

      get(:repayable_transactions, params: { destination_event_id: destination_event.public_id })

      listed = Nokogiri::HTML(response.body).css("[data-transaction-selection-transaction]").map { |row| JSON.parse(row["data-transaction-selection-transaction"]) }
      expect(listed.map { |transaction| transaction.values_at("amount", "max", "total") }).to eq([["40.00", "40.00", "100.00"]])
      expect(response.body).to include("$40.00 left to repay")

      snacks = create(:canonical_transaction, event: destination_event, amount_cents: -10_00, memo: "Snacks")
      post(:create, params: {
             disbursement: {
               name: "Repaying 2 expenses",
               source_event_id: source_event.public_id,
               event_id: destination_event.public_id,
               amount: "50.00",
               transfer_type: "repayment",
               repaid_ledger_item_ids: [expense.ledger_item.hashid, snacks.ledger_item.hashid]
             }
           })

      expect(Disbursement.last(2).map { |d| [d.repaid_ledger_item, d.amount] }).to contain_exactly([expense.ledger_item, 40_00], [snacks.ledger_item, 10_00])
      expect(expense.ledger_item.unrepaid_cents).to eq(0)
    end

    describe "of part of what's left" do
      def repay(amounts, amount:)
        post(:create, params: {
               disbursement: {
                 name: "Repaying 2 expenses",
                 source_event_id: source_event.public_id,
                 event_id: destination_event.public_id,
                 amount:,
                 transfer_type: "repayment",
                 repaid_ledger_item_ids: amounts.keys.map { |t| t.ledger_item.hashid },
                 repaid_amounts: amounts.to_h { |t, value| [t.ledger_item.hashid, value] }
               }
             })
      end

      let!(:snacks) { create(:canonical_transaction, event: destination_event, amount_cents: -10_00, memo: "Snacks") }

      it "repays each transaction for the amount chosen for it" do
        expect { repay({ expense => "40.00", snacks => "10.00" }, amount: "50.00") }.to change(Disbursement, :count).by(2)

        expect(Disbursement.last(2).map { |d| [d.repaid_ledger_item, d.amount] }).to contain_exactly([expense.ledger_item, 40_00], [snacks.ledger_item, 10_00])
        expect(expense.ledger_item.unrepaid_cents).to eq(60_00)
      end

      it "repays a single transaction for the amount chosen for it" do
        repay({ expense => "25.00" }, amount: "25.00")

        expect(Disbursement.last.repayment.amount_cents).to eq(25_00)
      end

      it "rejects more than what's left to repay, keeping the chosen amounts" do
        expect { repay({ expense => "100.01", snacks => "10.00" }, amount: "110.01") }.not_to change(Disbursement, :count)

        expect(response).to have_http_status(:unprocessable_content)
        expect(flash[:error]).to eq("Repay between $0.01 and the $100.00 left to repay on PIZZA.")
        expect(Nokogiri::HTML(response.body).at_css("input[name='disbursement[repaid_amounts][#{expense.ledger_item.hashid}]']")["value"]).to eq("100.01")
      end

      it "rejects nothing to repay" do
        expect { repay({ expense => "0", snacks => "10.00" }, amount: "10.00") }.not_to change(Disbursement, :count)

        expect(flash[:error]).to include("Repay between $0.01")
      end

      it "rejects a non-numeric amount" do
        expect { repay({ expense => "abc", snacks => "10.00" }, amount: "10.00") }.not_to change(Disbursement, :count)

        expect(response).to have_http_status(:unprocessable_content)
        expect(flash[:error]).to include("Repay between $0.01")
      end
    end

    describe "of several transactions" do
      let_it_be(:snacks) { create(:canonical_transaction, event: destination_event, amount_cents: -10_00, memo: "Snacks", category_slug: "food-fun") }
      let_it_be(:venue) { create(:canonical_transaction, event: destination_event, amount_cents: -23_45, memo: "Hall", category_slug: "venue") }
      let_it_be(:uncategorized) { create(:canonical_transaction, event: destination_event, amount_cents: -5_00, memo: "Misc") }

      def repay(amount: "138.45", **options)
        post(:create, params: {
               disbursement: {
                 name: "Repaying 4 expenses",
                 source_event_id: source_event.public_id,
                 event_id: destination_event.public_id,
                 amount:,
                 transfer_type: "repayment",
                 repaid_ledger_item_ids: [expense, snacks, venue, uncategorized].map { |t| t.ledger_item.hashid },
                 **options
               }
             })
      end

      it "creates a transfer per transaction, each with its category" do
        expect { repay }.to change(Disbursement, :count).by(4)

        expect(response).to redirect_to(event_transfers_path(source_event))
        expect(flash[:success]).to eq("4 transfers requested, one for each expense.")
        expect(Disbursement.last(4).map { |d| [d.source_transaction_category&.slug, d.amount, d.name, d.repaid_ledger_item.id] }).to contain_exactly(
          *[[expense, "food-fun", 100_00], [snacks, "food-fun", 10_00], [venue, "venue", 23_45], [uncategorized, nil, 5_00]].map do |transaction, slug, cents|
            [slug, cents, "Repaying #{transaction.ledger_item.memo}", transaction.ledger_item.id]
          end
        )
      end

      it "attaches an uploaded receipt to both sides of each transfer" do
        repay(file: [fixture_file_upload("receipt.png", "image/png")])

        receipts = Disbursement.last(4).flat_map { |d| [d.outgoing_disbursement, d.incoming_disbursement].map { |side| side.ledger_item.receipts.sole } }
        expect(receipts.size).to eq(8)
        expect(receipts.map { |receipt| receipt.file.byte_size }).to all(eq(File.size(file_fixture("receipt.png"))))
      end

      it "creates none of them when the amount doesn't match the total" do
        expect { repay(amount: "100.00") }.not_to change(Disbursement, :count)

        expect(flash[:error]).to include("must match the selected expense total")
      end

      context "when the sender can afford some but not all of them" do
        let(:source_event) { create(:event).tap { |event| create(:canonical_transaction, event:, amount_cents: 120_00) } }

        it "creates none of them" do
          expect { repay }.not_to change(Disbursement, :count)

          expect(flash[:error]).to include("enough money")
          expect(Repayment.unrepaid_ledger_items(destination_event)).to include(expense.ledger_item, venue.ledger_item)
          expect(expense.reload.category.slug).to eq("food-fun")
        end
      end
    end

    it "rejects more expenses than one request may repay" do
      hashids = Array.new(DisbursementsController::MAX_REPAID_EXPENSES_PER_REQUEST) { |i| "unknown#{i}" }.push(expense.ledger_item.hashid)

      expect do
        post(:create, params: {
               disbursement: {
                 name: "Paying back expenses",
                 source_event_id: source_event.public_id,
                 event_id: destination_event.public_id,
                 amount: "100.00",
                 transfer_type: "repayment",
                 repaid_ledger_item_ids: hashids
               }
             })
      end.not_to change(Disbursement, :count)

      expect(response).to have_http_status(:unprocessable_content)
      expect(flash[:error]).to eq("You can repay up to 25 expenses at a time.")
    end

    it "rejects an invalid selection without dropping it or revealing another organization's expense" do
      elsewhere = create(:canonical_transaction, event: create(:event), amount_cents: -23_45, memo: "Private expense")
      count = Disbursement.count
      post(:create, params: {
             disbursement: {
               name: "Paying back expenses",
               source_event_id: source_event.public_id,
               event_id: destination_event.public_id,
               amount: "123.45",
               transfer_type: "repayment",
               repaid_ledger_item_ids: [expense.ledger_item.hashid, elsewhere.ledger_item.hashid]
             }
           })

      expect(response).to have_http_status(:unprocessable_content)
      expect(Disbursement.count).to eq(count)
      expect(response.body).not_to include("Private expense")
      page = Nokogiri::HTML(response.body)
      expect(page.at_css("#disbursement_transfer_type_repayment")["checked"]).to eq("checked")
      expect(page.css("input[name='disbursement[repaid_ledger_item_ids][]']").map { |input| input["value"] }).to eq([expense.ledger_item.hashid])
    end

    def listed_hashids
      Nokogiri::HTML(response.body).css("[data-transaction-selection-id-param]").map { |row| row["data-transaction-selection-id-param"] }
    end

    def listed_amounts
      Nokogiri::HTML(response.body).css("[data-transaction-selection-transaction]").map { |row| JSON.parse(row["data-transaction-selection-transaction"])["amount"] }
    end

    it "lists the destination's unrepaid expenses" do
      create(:canonical_transaction, event: destination_event, amount_cents: 50_00) # income
      create(:canonical_transaction, event: create(:event), amount_cents: -50_00) # another org

      get(:repayable_transactions, params: { destination_event_id: destination_event.public_id })

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(%(<turbo-frame id="repayable_transactions">))
      expect(listed_hashids).to eq([expense.ledger_item.hashid])
      expect(listed_amounts).to eq(["100.00"])
    end

    it "leaves out transactions that have already been repaid" do
      post(:create, params: {
             disbursement: {
               name: "Paying back pizza",
               source_event_id: source_event.public_id,
               event_id: destination_event.public_id,
               amount: "100.00",
               transfer_type: "repayment",
               repaid_ledger_item_ids: [expense.ledger_item.hashid]
             }
           })

      get(:repayable_transactions, params: { destination_event_id: destination_event.public_id })

      expect(listed_hashids).to be_empty
      expect(response.body).to include("Nothing left to repay")
    end

    it "searches by memo" do
      create(:canonical_transaction, event: destination_event, amount_cents: -20_00, memo: "Stickers")

      get(:repayable_transactions, params: { destination_event_id: destination_event.public_id, q: "pizza" })

      expect(listed_hashids).to eq([expense.ledger_item.hashid])
    end

    it "matches the exact amount when the search is a number" do
      create(:canonical_transaction, event: destination_event, amount_cents: -20_00, memo: "Stickers")

      get(:repayable_transactions, params: { destination_event_id: destination_event.public_id, q: "$100" })

      expect(listed_hashids).to eq([expense.ledger_item.hashid])
    end

    it "filters by date range and category" do
      expense.update!(date: Date.new(2026, 3, 10))
      expense.ledger_item.update!(datetime: Date.new(2026, 3, 10))
      stickers = create(:canonical_transaction, event: destination_event, amount_cents: -20_00, memo: "Stickers", date: Date.new(2026, 5, 1), category_slug: "finance")
      stickers.ledger_item.update!(datetime: Date.new(2026, 5, 1))

      get(:repayable_transactions, params: { destination_event_id: destination_event.public_id, start: "2026-03-01", end: "2026-03-10" })
      expect(listed_hashids).to eq([expense.ledger_item.hashid])

      get(:repayable_transactions, params: { destination_event_id: destination_event.public_id, category: "finance" })
      expect(listed_hashids).to eq([stickers.ledger_item.hashid])
    end

    it "paginates" do
      stub_const("DisbursementsController::REPAYABLE_TRANSACTIONS_PER_PAGE", 1)
      create(:canonical_transaction, event: destination_event, amount_cents: -20_00, memo: "Stickers")

      get(:repayable_transactions, params: { destination_event_id: destination_event.public_id, page: 1 })
      page1 = listed_hashids
      get(:repayable_transactions, params: { destination_event_id: destination_event.public_id, page: 2 })
      page2 = listed_hashids

      expect(page1.size).to eq(1)
      expect(page2.size).to eq(1)
      expect(page1 & page2).to be_empty
    end

    it "flags which recipients the user can repay" do
      # Public organizations the user isn't on are only listed once they search.
      destination_event.update!(name: "Claude Clubhouse")
      stranger = create(:event, name: "Claude Clearinghouse", is_public: true, is_indexable: true)

      get(:event_search, params: { sending: "false", q: "Claude" }, format: :json)

      repayable = response.parsed_body.to_h { |option| [option["value"], option["repayable"]] }
      expect(repayable).to include(destination_event.public_id => true, stranger.public_id => true)
    end

    it "doesn't flag source organizations as repayable" do
      get(:event_search, params: { sending: "true" }, format: :json)

      expect(response.parsed_body).to all(satisfy { |option| !option.key?("repayable") })
      expect(response.parsed_body).not_to be_empty
    end

    it "lists nothing for organizations the user can't see" do
      sender.organizer_positions.find_by(event: destination_event).destroy!

      get(:repayable_transactions, params: { destination_event_id: destination_event.public_id })

      expect(listed_hashids).to be_empty
      expect(response.body).not_to include("Pizza")
    end

    it "lists a transparent organization's expenses to non-members, except verification micro-deposits" do
      destination_event.update_columns(is_public: true)
      sender.organizer_positions.find_by(event: destination_event).destroy!
      create(:canonical_transaction, event: destination_event, amount_cents: -32, memo: "ACCTVERIFY STRIPE")

      get(:repayable_transactions, params: { destination_event_id: destination_event.public_id })

      expect(listed_hashids).to eq([expense.ledger_item.hashid])
    end

    describe "#new" do
      it "prefills a repayment of the transaction from \"Repay this\"" do
        get(:new, params: { event_id: destination_event.slug, repaid_ledger_item_id: expense.ledger_item.hashid })

        expect(response).to have_http_status(:ok)
        page = Nokogiri::HTML(response.body)
        expect(page.at_css("#disbursement_transfer_type_repayment")["checked"]).to eq("checked")
        expect(page.at_css("input[name='disbursement[repaid_ledger_item_ids][]']")["value"]).to eq(expense.ledger_item.hashid)
        expect(page.at_css("#disbursement_repayment_amount")["value"]).to eq("100.00")
        expect(page.at_css("#disbursement_repayment_name")["value"]).to eq("Repaying PIZZA")
        expect(page.at_css("[data-transfer-type-target='repaidAmount']").text).to eq("$100.00")
      end

      it "keeps a name that was passed in" do
        get(:new, params: { event_id: destination_event.slug, repaid_ledger_item_id: expense.ledger_item.hashid, message: "Pizza night" })

        expect(Nokogiri::HTML(response.body).at_css("#disbursement_repayment_name")["value"]).to eq("Pizza night")
      end

      it "ignores a transaction that can't be repaid" do
        income = create(:canonical_transaction, event: destination_event, amount_cents: 50_00)

        get(:new, params: { event_id: destination_event.slug, repaid_ledger_item_id: income.ledger_item.hashid })

        expect(response).to have_http_status(:ok)
        page = Nokogiri::HTML(response.body)
        expect(page.at_css("#disbursement_transfer_type_repayment")["checked"]).to be_nil
        expect(page.css("input[name='disbursement[repaid_ledger_item_ids][]']")).to be_empty
      end

      it "ignores a transaction from another organization" do
        elsewhere = create(:canonical_transaction, event: source_event, amount_cents: -50_00)

        get(:new, params: { event_id: destination_event.slug, repaid_ledger_item_id: elsewhere.ledger_item.hashid })

        expect(Nokogiri::HTML(response.body).css("input[name='disbursement[repaid_ledger_item_ids][]']")).to be_empty
      end

      it "ignores the transaction when the user can't repay the organization" do
        sender.update!(access_level: :auditor) # auditors can open the form for any organization
        sender.organizer_positions.find_by(event: destination_event).destroy!

        get(:new, params: { event_id: destination_event.slug, repaid_ledger_item_id: expense.ledger_item.hashid })

        expect(response).to have_http_status(:ok)
        expect(Nokogiri::HTML(response.body).css("input[name='disbursement[repaid_ledger_item_ids][]']")).to be_empty
        expect(response.body).not_to include("Repaying")
      end
    end
  end
end
