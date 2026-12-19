# frozen_string_literal: true

require "rails_helper"

RSpec.describe "public_activity/invoice/_paid" do
  let(:user) { create(:user) }
  let(:invoice) { create(:invoice) }

  before do
    def view.current_user = nil
    allow_any_instance_of(Sponsor).to receive(:create_stripe_customer).and_return(true)
    allow(invoice).to receive(:ledger_item).and_return(create(:ledger_item, amount_cents: 5000))
  end

  def render_activity
    activity = PublicActivity::Activity.create!(trackable: invoice, key: "invoice.paid", owner: nil)
    render partial: "public_activity/invoice/paid", locals: { activity:, p: {}, current_user: user }
  end

  it "describes an ordinary invoice as paid by the sponsor" do
    render_activity

    expect(rendered).to include("#{invoice.sponsor.name} paid a")
    expect(rendered).not_to include("personal charge")
  end

  it "describes a paid personal-charge invoice as a repayment and links the charge" do
    charge = create(:ledger_item)
    allow(invoice).to receive(:personal_transaction).and_return(PersonalTransaction.new(ledger_item: charge, invoice:, reporter: user))

    render_activity

    expect(rendered).to include("#{invoice.sponsor.name} repaid")
    expect(rendered).to include("for the personal charge")
    expect(Nokogiri::HTML(rendered).css("a").map { |a| a["href"] }).to include(ledger_item_path(charge))
  end
end
