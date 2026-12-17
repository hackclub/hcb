# frozen_string_literal: true

require "rails_helper"

RSpec.describe HcbCode, type: :model do
  def count_queries
    count = 0
    subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
      count += 1 unless payload[:name] == "SCHEMA"
    end
    yield
    count
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber)
  end

  def stub_payment_legal_entity(payment)
    legal_entity = double("LegalEntity", payable?: false, default_payout_method: nil).as_null_object
    allow(payment).to receive(:legal_entity).and_return(legal_entity)
  end

  describe "disbursement integration" do
    describe "#outgoing_disbursement?" do
      it "returns true for HCB-500-* codes" do
        disbursement = create(:disbursement)
        hcb_code = HcbCode.find_or_create_by(hcb_code: "HCB-500-#{disbursement.id}")

        expect(hcb_code.outgoing_disbursement?).to be true
      end

      it "returns false for HCB-550-* codes" do
        disbursement = create(:disbursement)
        hcb_code = HcbCode.find_or_create_by(hcb_code: "HCB-550-#{disbursement.id}")

        expect(hcb_code.outgoing_disbursement?).to be false
      end
    end

    describe "#incoming_disbursement?" do
      it "returns true for HCB-550-* codes" do
        disbursement = create(:disbursement)
        hcb_code = HcbCode.find_or_create_by(hcb_code: "HCB-550-#{disbursement.id}")

        expect(hcb_code.incoming_disbursement?).to be true
      end

      it "returns false for HCB-500-* codes" do
        disbursement = create(:disbursement)
        hcb_code = HcbCode.find_or_create_by(hcb_code: "HCB-500-#{disbursement.id}")

        expect(hcb_code.incoming_disbursement?).to be false
      end
    end

    describe "#outgoing_disbursement" do
      it "returns nil for non-disbursement codes" do
        hcb_code = HcbCode.find_or_create_by(hcb_code: "HCB-100-1")
        expect(hcb_code.outgoing_disbursement).to be_nil
      end

      it "memoizes the result so repeated calls do not query" do
        disbursement = create(:disbursement)
        hcb_code = HcbCode.find_or_create_by(hcb_code: disbursement.outgoing_hcb_code)
        hcb_code.outgoing_disbursement # populate

        allow(Disbursement).to receive(:find_by).and_call_original
        hcb_code.outgoing_disbursement
        expect(Disbursement).not_to have_received(:find_by)
      end

      it "memoizes nil results too (so a missing disbursement doesn't re-query)" do
        hcb_code = HcbCode.find_or_create_by(hcb_code: "HCB-500-0")
        expect(hcb_code.outgoing_disbursement).to be_nil

        allow(Disbursement).to receive(:find_by).and_call_original
        hcb_code.outgoing_disbursement
        expect(Disbursement).not_to have_received(:find_by)
      end

      it "honors the writer (used by FilterTypePreloader)" do
        disbursement = create(:disbursement)
        hcb_code = HcbCode.find_or_create_by(hcb_code: disbursement.outgoing_hcb_code)

        sentinel = Object.new
        hcb_code.outgoing_disbursement = sentinel
        expect(hcb_code.outgoing_disbursement).to equal(sentinel)
      end

      it "resolves to the outgoing lens with a negative amount" do
        disbursement = create(:disbursement)
        hcb_code = HcbCode.find_or_create_by(hcb_code: disbursement.outgoing_hcb_code)

        expect(hcb_code.outgoing_disbursement).to be_a(Disbursement::Outgoing)
        expect(hcb_code.outgoing_disbursement.id).to eq(disbursement.id)
        expect(hcb_code.outgoing_disbursement.amount).to eq(-disbursement.amount)
      end
    end

    describe "#incoming_disbursement" do
      it "returns nil for non-disbursement codes" do
        hcb_code = HcbCode.find_or_create_by(hcb_code: "HCB-100-1")
        expect(hcb_code.incoming_disbursement).to be_nil
      end

      it "memoizes the result so repeated calls do not query" do
        disbursement = create(:disbursement)
        hcb_code = HcbCode.find_or_create_by(hcb_code: disbursement.incoming_hcb_code)
        hcb_code.incoming_disbursement # populate

        allow(Disbursement).to receive(:find_by).and_call_original
        hcb_code.incoming_disbursement
        expect(Disbursement).not_to have_received(:find_by)
      end

      it "memoizes nil results too" do
        hcb_code = HcbCode.find_or_create_by(hcb_code: "HCB-550-0")
        expect(hcb_code.incoming_disbursement).to be_nil

        allow(Disbursement).to receive(:find_by).and_call_original
        hcb_code.incoming_disbursement
        expect(Disbursement).not_to have_received(:find_by)
      end

      it "honors the writer (used by FilterTypePreloader)" do
        disbursement = create(:disbursement)
        hcb_code = HcbCode.find_or_create_by(hcb_code: disbursement.incoming_hcb_code)

        sentinel = Object.new
        hcb_code.incoming_disbursement = sentinel
        expect(hcb_code.incoming_disbursement).to equal(sentinel)
      end

      it "resolves to the incoming lens with a positive amount" do
        disbursement = create(:disbursement)
        hcb_code = HcbCode.find_or_create_by(hcb_code: disbursement.incoming_hcb_code)

        expect(hcb_code.incoming_disbursement).to be_a(Disbursement::Incoming)
        expect(hcb_code.incoming_disbursement.id).to eq(disbursement.id)
        expect(hcb_code.incoming_disbursement.amount).to eq(disbursement.amount)
      end
    end

    describe "#amount_cents_by_event" do
      let(:event) { create(:event) }

      it "returns the negative outgoing amount for an outgoing disbursement code" do
        disbursement = create(:disbursement)
        hcb_code = HcbCode.find_or_create_by(hcb_code: disbursement.outgoing_hcb_code)

        expect(hcb_code.amount_cents_by_event(event)).to eq(-disbursement.amount)
      end

      it "returns the positive incoming amount for an incoming disbursement code" do
        disbursement = create(:disbursement)
        hcb_code = HcbCode.find_or_create_by(hcb_code: disbursement.incoming_hcb_code)

        expect(hcb_code.amount_cents_by_event(event)).to eq(disbursement.amount)
      end

      it "resolves disbursement amounts without the deprecated HcbCode#disbursement accessors" do
        disbursement = create(:disbursement)
        hcb_code = HcbCode.find_or_create_by(hcb_code: disbursement.outgoing_hcb_code)

        expect(Rails.application.deprecators[:hcb]).not_to receive(:warn)
        hcb_code.amount_cents_by_event(event)
      end
    end

    # The goal is to deprecate this method entirely with the disbursement splitting work
    describe "#events" do
      context "with a disbursement that has canonical pending transactions" do
        let(:source_event) { create(:event) }
        let(:destination_event) { create(:event) }
        let(:disbursement) do
          create(:disbursement, source_event: source_event, event: destination_event)
        end

        before do
          # Create CPTs for the disbursement with both events
          outgoing_cpt = create(:canonical_pending_transaction, amount_cents: -disbursement.amount)
          outgoing_cpt.update_column(:hcb_code, disbursement.outgoing_hcb_code)
          create(:canonical_pending_event_mapping, canonical_pending_transaction: outgoing_cpt, event: source_event)

          incoming_cpt = create(:canonical_pending_transaction, amount_cents: disbursement.amount)
          incoming_cpt.update_column(:hcb_code, disbursement.outgoing_hcb_code)
          create(:canonical_pending_event_mapping, canonical_pending_transaction: incoming_cpt, event: destination_event)
        end

        it "returns both source and destination events" do
          hcb_code = HcbCode.find_by(hcb_code: disbursement.outgoing_hcb_code)
          hcb_code.instance_variable_set(:@events, nil)

          expect(hcb_code.events).to contain_exactly(source_event, destination_event)
        end

        it "runs no queries on a second call" do
          hcb_code = HcbCode.find_by(hcb_code: disbursement.outgoing_hcb_code)
          hcb_code.events.to_a

          expect(count_queries { expect(hcb_code.events.to_a).to contain_exactly(source_event, destination_event) }).to eq(0)
        end
      end

      context "with a disbursement that has no transactions" do
        let(:source_event) { create(:event) }
        let(:destination_event) { create(:event) }
        let(:disbursement) do
          create(:disbursement, source_event: source_event, event: destination_event)
        end

        it "falls back to the disbursement's source event for outgoing hcb_code" do
          hcb_code = HcbCode.find_by(hcb_code: disbursement.outgoing_hcb_code)

          expect(hcb_code.events).to include(source_event)
        end

        it "falls back to the disbursement's destination event for incoming hcb_code" do
          hcb_code = HcbCode.find_by(hcb_code: disbursement.incoming_hcb_code)

          expect(hcb_code.events).to include(destination_event)
        end

        it "runs no queries on a second call" do
          hcb_code = HcbCode.find_by(hcb_code: disbursement.outgoing_hcb_code)
          hcb_code.events.to_a

          expect(count_queries { expect(hcb_code.events.to_a).to eq([source_event]) }).to eq(0)
        end
      end
    end

    describe "#event" do
      context "with a disbursement that has canonical pending transactions" do
        let(:source_event) { create(:event) }
        let(:destination_event) { create(:event) }
        let(:disbursement) do
          create(:disbursement, source_event: source_event, event: destination_event)
        end

        before do
          outgoing_cpt = create(:canonical_pending_transaction, amount_cents: -disbursement.amount)
          outgoing_cpt.update_column(:hcb_code, disbursement.outgoing_hcb_code)
          create(:canonical_pending_event_mapping, canonical_pending_transaction: outgoing_cpt, event: source_event)
        end

        it "returns the first event" do
          hcb_code = HcbCode.find_by(hcb_code: disbursement.outgoing_hcb_code)
          hcb_code.instance_variable_set(:@events, nil)

          expect(hcb_code.event).to eq(source_event)
        end
      end
    end

    describe "#type" do
      it "returns :disbursement for outgoing disbursement codes" do
        disbursement = create(:disbursement)
        hcb_code = HcbCode.find_or_create_by(hcb_code: disbursement.outgoing_hcb_code)

        expect(hcb_code.type).to eq(:disbursement)
      end

      it "returns :disbursement for incoming disbursement codes" do
        disbursement = create(:disbursement)
        hcb_code = HcbCode.find_or_create_by(hcb_code: disbursement.incoming_hcb_code)

        expect(hcb_code.type).to eq(:disbursement)
      end

      context "with a card grant disbursement" do
        it "returns :card_grant" do
          disbursement = create(:disbursement)
          stripe_card = create(:stripe_card, :with_stripe_id)
          user = create(:user)
          sent_by = create(:user)

          # Insert card_grant directly via SQL to bypass all callbacks
          CardGrant.insert!({
                              disbursement_id: disbursement.id,
                              event_id: disbursement.source_event.id,
                              stripe_card_id: stripe_card.id,
                              user_id: user.id,
                              sent_by_id: sent_by.id,
                              email: "test@example.com",
                              amount_cents: 1000,
                              invite_message: "Test invite message",
                              expiration_at: 1.year.from_now,
                              created_at: Time.current,
                              updated_at: Time.current
                            })

          hcb_code = HcbCode.find_or_create_by(hcb_code: disbursement.outgoing_hcb_code)

          expect(hcb_code.type).to eq(:card_grant)
        end
      end

      it "returns :check_deposit for check deposit codes" do
        hcb_code = HcbCode.new(hcb_code: "HCB-402-1")

        expect(hcb_code.type).to eq(:check_deposit)
      end
    end

    describe "#shared_commentable?" do
      let(:disbursement) { create(:disbursement) }

      it "returns true for outgoing disbursement codes" do
        outgoing = HcbCode.find_or_create_by(hcb_code: disbursement.outgoing_hcb_code)

        expect(outgoing.shared_commentable?).to be true
      end

      it "returns true for incoming disbursement codes" do
        incoming = HcbCode.find_or_create_by(hcb_code: disbursement.incoming_hcb_code)

        expect(incoming.shared_commentable?).to be true
      end

      it "returns false for non-disbursement codes" do
        hcb_code = create(:hcb_code)

        expect(hcb_code.shared_commentable?).to be false
      end
    end

    describe "#shared_commentable" do
      let(:disbursement) { create(:disbursement) }

      it "returns the Disbursement for outgoing disbursement codes" do
        outgoing = HcbCode.find_or_create_by(hcb_code: disbursement.outgoing_hcb_code)

        expect(outgoing.shared_commentable).to eq(disbursement)
      end

      it "returns the Disbursement for incoming disbursement codes" do
        incoming = HcbCode.find_or_create_by(hcb_code: disbursement.incoming_hcb_code)

        expect(incoming.shared_commentable).to eq(disbursement)
      end

      it "returns nil for non-disbursement codes" do
        hcb_code = create(:hcb_code)

        expect(hcb_code.shared_commentable).to be_nil
      end
    end

    describe "#all_comments" do
      let(:disbursement) { create(:disbursement) }
      let(:user) { create(:user) }

      it "includes comments on both the HcbCode and the Disbursement" do
        outgoing = HcbCode.find_or_create_by(hcb_code: disbursement.outgoing_hcb_code)
        hcb_code_comment = create(:comment, commentable: outgoing, user:)
        disbursement_comment = create(:comment, commentable: disbursement, user:)

        expect(outgoing.all_comments).to include(hcb_code_comment, disbursement_comment)
      end

      it "does not include comments from the paired HcbCode" do
        outgoing = HcbCode.find_or_create_by(hcb_code: disbursement.outgoing_hcb_code)
        incoming = HcbCode.find_or_create_by(hcb_code: disbursement.incoming_hcb_code)
        incoming_comment = create(:comment, commentable: incoming, user:)

        expect(outgoing.all_comments).not_to include(incoming_comment)
      end

      it "returns regular comments for non-disbursement codes" do
        hcb_code = create(:hcb_code)
        comment = create(:comment, commentable: hcb_code, user:)

        expect(hcb_code.all_comments).to include(comment)
      end

      it "is the ledger item's comments when the code has one" do
        disbursement = create(:disbursement)
        hcb_code = disbursement.outgoing_disbursement.local_hcb_code
        hcb_code.update!(ledger_item: create(:ledger_item, linked_object: disbursement.outgoing_disbursement))
        on_item = create(:comment, commentable: hcb_code.ledger_item, user:)
        shared = create(:comment, commentable: disbursement, user:)

        expect(hcb_code.all_comments).to contain_exactly(on_item, shared)
      end

      context "when the code belongs to a payment payout" do
        let(:event) { create(:event, :with_positive_balance) }
        let(:payee) { create(:payee, event:) }
        let(:payment) do
          p = build(:payment, payee:)
          stub_payment_legal_entity(p)
          p.save!
          p
        end
        let(:wire) { create(:wire, account_number: "DE89370400440532013000", event:) }

        before do
          stub_request(:get, /api\.column\.com\/institutions/).to_return_json(status: 200, body: { country_code: "DE" })
          create(:payment_attempt, :wire, payment:, payout: wire, payout_method: create(:legal_entity_payout_method_wire, details: build(:wire_payout_method_details, account_number: "DE89370400440532013000", bic_code: "DEUTDEDB", recipient_country: :DE, address_city: "Berlin", address_postal_code: "10115", address_state: "Berlin")))
        end

        it "shares comments with the Payment" do
          hcb_code = wire.local_hcb_code
          hcb_code_comment = create(:comment, commentable: hcb_code.ledger_item || hcb_code, user:)
          payment_comment = create(:comment, commentable: payment, user:)

          expect(hcb_code.shared_commentable?).to be true
          expect(hcb_code.shared_commentable).to eq(payment)
          expect(hcb_code.shared_commentable_label).to eq(payee.display_name)
          expect(hcb_code.all_comments).to contain_exactly(hcb_code_comment, payment_comment)
        end

        it "doesn't share comments on a wire outside of a payment" do
          hcb_code = create(:wire, account_number: "DE89370400440532013000", event:).local_hcb_code

          expect(hcb_code.shared_commentable?).to be false
          expect(hcb_code.shared_commentable).to be_nil
        end
      end
    end

    describe "#comments_count" do
      it "reads the counts cached on the ledger item" do
        hcb_code = create(:hcb_code, ledger_item: create(:ledger_item))
        create(:comment, commentable: hcb_code.ledger_item)
        create(:comment, commentable: hcb_code.ledger_item, admin_only: true)

        hcb_code.reload
        expect(hcb_code.comments_count).to eq(2)
        expect(hcb_code.not_admin_only_comments_count).to eq(1)
      end

      it "counts the code's own comments when it has no ledger item" do
        hcb_code = create(:hcb_code)
        create(:comment, commentable: hcb_code)
        create(:comment, commentable: hcb_code, admin_only: true)

        expect(hcb_code.comments_count).to eq(2)
        expect(hcb_code.not_admin_only_comments_count).to eq(1)
      end
    end

    describe "#humanized_type" do
      it "returns 'Transfer' for disbursements" do
        disbursement = create(:disbursement)
        hcb_code = HcbCode.find_or_create_by(hcb_code: disbursement.outgoing_hcb_code)

        expect(hcb_code.humanized_type).to eq("Transfer")
      end

      it "returns 'Card grant' for card grant disbursements" do
        disbursement = create(:disbursement)
        stripe_card = create(:stripe_card, :with_stripe_id)
        user = create(:user)
        sent_by = create(:user)

        # Insert card_grant directly via SQL to bypass all callbacks
        CardGrant.insert!({
                            disbursement_id: disbursement.id,
                            event_id: disbursement.source_event.id,
                            stripe_card_id: stripe_card.id,
                            user_id: user.id,
                            sent_by_id: sent_by.id,
                            email: "test@example.com",
                            amount_cents: 1000,
                            invite_message: "Test invite message",
                            expiration_at: 1.year.from_now,
                            created_at: Time.current,
                            updated_at: Time.current
                          })

        hcb_code = HcbCode.find_or_create_by(hcb_code: disbursement.outgoing_hcb_code)

        expect(hcb_code.humanized_type).to eq("Card grant")
      end

      it "returns 'Check deposit' for check deposits" do
        hcb_code = HcbCode.new(hcb_code: "HCB-402-1")

        expect(hcb_code.humanized_type).to eq("Check deposit")
      end
    end
  end
end
