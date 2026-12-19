# frozen_string_literal: true

require "rails_helper"

RSpec.describe "public_activity/invoice/_refunded" do
  let(:admin) { create(:user, :make_admin, full_name: "Ada Admin") }
  let(:sponsor) { create(:sponsor, name: "Acme Corp") }
  let(:invoice) { create(:invoice, sponsor:, item_amount: 100_00, amount_due: 100_00, due_date: 30.days.from_now) }

  before do
    allow_any_instance_of(Sponsor).to receive(:create_stripe_customer).and_return(true)
    def view.current_user = nil
  end

  def render_activity(activity)
    render partial: "public_activity/invoice/refunded", locals: { activity:, p: {}, current_user: nil }
    Nokogiri::HTML(rendered).text.squish
  end

  it "shows the admin and the amount refunded" do
    activity = PublicActivity::Activity.create!(trackable: invoice, key: "invoice.refunded", owner: admin, parameters: { amount_cents: 25_00 })

    text = render_activity(activity)

    expect(text).to include("Ada Admin")
    expect(text).to include("refunded $25.00 of a $100.00 invoice paid by Acme Corp")
  end

  it "says the invoice was refunded when Stripe refunded it" do
    activity = PublicActivity::Activity.create!(trackable: invoice, key: "invoice.refunded", owner: nil)

    expect(render_activity(activity)).to include("A $100.00 invoice paid by Acme Corp to #{invoice.event.name} was refunded")
  end

  context "when the invoice repays a personal charge" do
    let(:charge) { create(:ledger_item, custom_memo: "Amazon order") }

    before do
      allow(invoice).to receive(:personal_transaction).and_return(PersonalTransaction.new(ledger_item: charge, invoice:, reporter: admin))
    end

    it "calls out the repayment when an admin refunded it" do
      activity = PublicActivity::Activity.create!(trackable: invoice, key: "invoice.refunded", owner: admin, parameters: { amount_cents: 25_00 })

      expect(render_activity(activity)).to include("refunded $25.00 of Acme Corp's $100.00 repayment for the personal charge Amazon order")
      expect(Nokogiri::HTML(rendered).css("a").map { |a| a["href"] }).to include(ledger_item_path(charge))
    end

    it "calls out the repayment when Stripe refunded it" do
      activity = PublicActivity::Activity.create!(trackable: invoice, key: "invoice.refunded", owner: nil)

      expect(render_activity(activity)).to include("Acme Corp's $100.00 repayment for the personal charge Amazon order on #{invoice.event.name} was refunded")
    end
  end
end
