# frozen_string_literal: true

require "rails_helper"

# The "Payment details" modals put the card's icon and last 4 digits in their title
RSpec.describe "Payment details modal title", type: :view do
  before do
    allow_any_instance_of(Sponsor).to receive(:create_stripe_customer).and_return(true)
    allow_any_instance_of(Sponsor).to receive(:update_stripe_customer).and_return(true)
    allow_any_instance_of(Donation).to receive(:create_stripe_payment_intent)
    allow_any_instance_of(Donation).to receive(:stripe_obj).and_return({ payment_method: { type: "card", card: { brand: "visa", funding: "credit", last4: "4242" } } })
    allow_any_instance_of(Invoice).to receive_messages(payment_method_type: "card", payment_method_card_brand: "visa", payment_method_card_funding: "credit", payment_method_card_last4: "4242")
    without_partial_double_verification do
      allow(view).to receive(:allowed_to?) { |rule, *| rule == :view_card_number? }
    end
  end

  %i[donation invoice].each do |type|
    describe type.to_s do
      let(:record) { create(type) }

      def expect_card_in_title
        heading = Nokogiri::HTML5.fragment(rendered).at_css("[id^='payment_details_'] h2")

        expect(heading.text.squish).to eq("Payment details••••4242")
        expect(heading.at_css("span.inline-flex svg")).to be_present
      end

      it "renders its markup on the ledger item page" do
        ledger_item = create(:ledger_item)
        allow(ledger_item).to receive(:linked_object).and_return(record)

        render partial: "ledger/items/linked_objects/#{type}", locals: { ledger_item: }

        expect_card_in_title
      end

      it "renders its markup on the HCB code page" do
        assign(:hcb_code, record.local_hcb_code)

        render partial: "hcb_codes/transaction_types/#{type}"

        expect_card_in_title
      end
    end
  end
end
