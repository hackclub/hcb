# frozen_string_literal: true

require "rails_helper"

RSpec.describe "public_activity/invoice/_create" do
  let(:user) { create(:user) }
  let(:invoice) { create(:invoice) }

  before do
    def view.current_user = nil
    allow_any_instance_of(Sponsor).to receive(:create_stripe_customer).and_return(true)
  end

  def render_activity(current_user: user)
    activity = PublicActivity::Activity.create!(trackable: invoice, key: "invoice.create", owner: user)
    render partial: "public_activity/invoice/create", locals: { activity:, p: {}, current_user: }
    Nokogiri::HTML(rendered).text.squish
  end

  it "describes an ordinary invoice as sent to the sponsor" do
    render_activity

    expect(rendered).to include("invoice to #{invoice.sponsor.name}")
    expect(rendered).not_to include("personal charge")
  end

  context "when the invoice repays a personal charge" do
    let(:cardholder) { create(:user) }
    let!(:charge) { create(:personal_transaction, invoice:, cardholder:, reporter: user).ledger_item }

    it "names the sponsor and links the charge when someone else marked it" do
      text = render_activity

      expect(text).to include("as a personal charge and sent #{invoice.sponsor.name} a")
      expect(text).to include("repayment invoice on #{invoice.event.name}")
      expect(Nokogiri::HTML(rendered).css("a").map { |a| a["href"] }).to include(ledger_item_path(charge))
    end

    context "when the person who marked it only shares the cardholder's name" do
      let(:invoice) { create(:invoice, sponsor: create(:sponsor, name: user.name)) }

      it "names the sponsor" do
        expect(render_activity).to include("as a personal charge and sent #{user.name} a")
      end
    end

    context "when the cardholder marked their own charge" do
      let(:cardholder) { user }

      it "says \"yourself\" to the cardholder" do
        expect(charge.author_id).to eq(user.id)
        expect(render_activity).to include("as a personal charge and sent yourself a")
      end

      it "says \"themselves\" to everyone else" do
        expect(render_activity(current_user: create(:user))).to include("as a personal charge and sent themselves a")
      end
    end
  end
end
