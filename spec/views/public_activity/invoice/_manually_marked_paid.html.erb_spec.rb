# frozen_string_literal: true

require "rails_helper"

RSpec.describe "public_activity/invoice/_manually_marked_paid" do
  let(:user) { create(:user, full_name: "Sam Organizer") }
  let(:invoice) { create(:invoice, sponsor: create(:sponsor, name: "Acme Corp"), amount_due: 100_00, due_date: 30.days.from_now) }

  before do
    allow_any_instance_of(Sponsor).to receive(:create_stripe_customer).and_return(true)
    def view.current_user = nil
  end

  it "shows who marked it paid and why" do
    activity = PublicActivity::Activity.create!(trackable: invoice, key: "invoice.manually_marked_paid", owner: user, parameters: { reason: "Paid by check" })

    render partial: "public_activity/invoice/manually_marked_paid", locals: { activity:, p: {}, current_user: nil }

    text = Nokogiri::HTML(rendered).text.squish
    expect(text).to include("Sam Organizer")
    expect(text).to include("manually marked a $100.00 invoice to Acme Corp")
    expect(text).to include("Paid by check")
    expect(text).not_to include("voided")
  end

  it "calls out a personal-charge repayment invoice marked paid and links the charge" do
    charge = create(:ledger_item, custom_memo: "Amazon order")
    allow(invoice).to receive(:personal_transaction).and_return(PersonalTransaction.new(ledger_item: charge, invoice:, reporter: user))
    activity = PublicActivity::Activity.create!(trackable: invoice, key: "invoice.manually_marked_paid", owner: user, parameters: { reason: "Repaid by Venmo" })

    render partial: "public_activity/invoice/manually_marked_paid", locals: { activity:, p: {}, current_user: nil }

    html = Nokogiri::HTML(rendered)
    text = html.text.squish
    expect(text).to include("manually marked the $100.00 repayment invoice to Acme Corp for the personal charge Amazon order")
    expect(text).to include("as paid")
    expect(text).to include("Repaid by Venmo")
    expect(html.css("a").map { |a| a["href"] }).to include(ledger_item_path(charge))
  end
end
