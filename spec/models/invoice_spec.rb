# frozen_string_literal: true

require "rails_helper"

RSpec.describe Invoice, type: :model do
  before do
    expect_any_instance_of(Sponsor).to receive(:create_stripe_customer).and_return(true)
  end

  it "is valid" do
    invoice = create(:invoice)
    expect(invoice).to be_valid
  end

  describe "ledger item" do
    it "eagerly creates an intended ledger item on create" do
      invoice = create(:invoice)

      item = invoice.ledger_item
      expect(item).to be_present
      expect(item.linked_object).to eq(invoice)
      expect(item.status).to eq("intended")
      expect(item.amount_cents).to eq(0)
      # intended_at captures the creation time and is preserved through refresh!.
      expect(item.intended_at).to be_within(1.second).of(invoice.created_at)
      expect(item.datetime).to be_within(1.second).of(invoice.created_at)
      # Mapped to the event's ledger via the linked object, even without a CPT.
      expect(item.primary_ledger).to eq(invoice.event.ledger)
    end

    it "reuses the eager ledger item when the invoice's pending transaction is created" do
      invoice = create(:invoice)
      eager_item = invoice.ledger_item

      raw_pending_invoice_transaction = create(:raw_pending_invoice_transaction, invoice_transaction_id: invoice.id)
      cpt = create(:canonical_pending_transaction, raw_pending_invoice_transaction:)

      # The CPT resolves its ledger item via the linked object (the invoice),
      # so it reuses the eager item rather than creating a duplicate.
      expect(cpt.reload.ledger_item).to eq(eager_item)
      expect(Ledger::Item.where(linked_object: invoice).count).to eq(1)
    end

    it "exists before the organizer notification email is enqueued" do
      # The email links to the ledger item, so the item has to be created before
      # the mail job is enqueued (after_commit callbacks run in definition order).
      allow(InvoiceMailer).to receive(:with).and_wrap_original do |original, **params|
        expect(params[:invoice].ledger_item).to be_present
        original.call(**params)
      end

      expect { create(:invoice) }.to have_enqueued_mail(InvoiceMailer, :notify_organizers_sent).once
    end

    it "shows the intended item as canceled when the invoice is voided before payment" do
      invoice = create(:invoice)
      item = invoice.ledger_item

      invoice.mark_void!

      expect(item.reload.status).to eq("canceled")
    end
  end

  describe "activities" do
    around { |example| PublicActivity.with_tracking { example.run } }

    let_it_be(:user) { create(:user) }

    it "logs a void owned by the voider" do
      invoice = create(:invoice, voided_by: user, due_date: 30.days.from_now)

      expect { invoice.mark_void! }.to change { PublicActivity::Activity.where(trackable: invoice, key: "invoice.void").count }.by(1)

      activity = PublicActivity::Activity.find_by(trackable: invoice, key: "invoice.void")
      expect(activity.owner).to eq(user)
      expect(activity.event_id).to eq(invoice.event.id)
      expect(activity.recipient).to be_nil
    end

    it "doesn't log a void when told not to (manually marking as paid)" do
      invoice = create(:invoice, voided_by: user, due_date: 30.days.from_now)

      expect { invoice.mark_void!(false) }.not_to(change { PublicActivity::Activity.where(key: "invoice.void").count })
      expect(invoice).to be_void_v2
    end

    it "logs a refund owned by the refunder, with the amount refunded" do
      invoice = create(:invoice, aasm_state: "paid_v2", due_date: 30.days.from_now)

      invoice.mark_refunded!(user, 5_00)

      activity = PublicActivity::Activity.find_by!(trackable: invoice, key: "invoice.refunded")
      expect(activity.owner).to eq(user)
      expect(activity.parameters).to eq(amount_cents: 5_00)
      expect(activity.event_id).to eq(invoice.event.id)
    end

    it "logs an ownerless refund when there's no refunder (Stripe webhook)" do
      invoice = create(:invoice, aasm_state: "paid_v2", due_date: 30.days.from_now)

      invoice.mark_refunded!

      activity = PublicActivity::Activity.find_by!(trackable: invoice, key: "invoice.refunded")
      expect(activity.owner).to be_nil
      expect(activity.parameters).to eq({})
    end
  end

  describe "state timestamps" do
    it "records when an invoice is paid and refunded" do
      invoice = create(:invoice)
      expect(invoice).to have_attributes(paid_v2_at: nil, refunded_v2_at: nil)

      freeze_time do
        invoice.mark_paid!
        expect(invoice.reload).to have_attributes(paid_v2_at: Time.current, refunded_v2_at: nil)
      end

      paid_v2_at = invoice.paid_v2_at
      travel_to 1.day.from_now do
        invoice.mark_refunded!
        expect(invoice.reload).to have_attributes(paid_v2_at:, refunded_v2_at: be_within(1.second).of(Time.current))
      end
    end
  end

end
