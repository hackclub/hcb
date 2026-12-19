# frozen_string_literal: true

require "rails_helper"

RSpec.describe "public_activity/invoice/_void" do
  let(:user) { create(:user, full_name: "Sam Organizer") }
  let(:invoice) { create(:invoice, sponsor: create(:sponsor, name: "Acme Corp"), amount_due: 100_00, due_date: 30.days.from_now) }

  before do
    allow_any_instance_of(Sponsor).to receive(:create_stripe_customer).and_return(true)
    def view.current_user = nil
  end

  it "shows who voided the invoice" do
    activity = PublicActivity::Activity.create!(trackable: invoice, key: "invoice.void", owner: user)

    render partial: "public_activity/invoice/void", locals: { activity:, p: {}, current_user: nil }

    text = Nokogiri::HTML(rendered).text.squish
    expect(text).to include("Sam Organizer")
    expect(text).to include("voided a $100.00 invoice to Acme Corp")
  end

  it "calls out a voided personal-charge repayment invoice and links the charge" do
    charge = create(:ledger_item, custom_memo: "Amazon order")
    allow(invoice).to receive(:personal_transaction).and_return(PersonalTransaction.new(ledger_item: charge, invoice:, reporter: user))
    activity = PublicActivity::Activity.create!(trackable: invoice, key: "invoice.void", owner: user)

    render partial: "public_activity/invoice/void", locals: { activity:, p: {}, current_user: nil }

    html = Nokogiri::HTML(rendered)
    expect(html.text.squish).to include("voided the $100.00 repayment invoice to Acme Corp for the personal charge Amazon order")
    expect(html.css("a").map { |a| a["href"] }).to include(ledger_item_path(charge))
  end
end
