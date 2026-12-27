# frozen_string_literal: true

require "rails_helper"

RSpec.describe "ledger/items/linked_objects/_invoice" do
  let(:event) { create(:event) }
  let(:sponsor) { create(:sponsor, event:, name: "Raviga Capital", address_country: "US") }
  let(:invoice) { create(:invoice, sponsor:, event:, due_date: 30.days.from_now) }
  let(:ledger_item) { invoice.reload.ledger_item }

  def allow_rules(*allowed)
    allow(view).to receive(:allowed_to?) { |rule, *| allowed.include?(rule) }
  end

  before do
    allow_any_instance_of(Sponsor).to receive(:create_stripe_customer).and_return(true)
    allow_any_instance_of(Sponsor).to receive(:update_stripe_customer).and_return(true)
  end

  it "links to the sponsor and its edit page for members" do
    without_partial_double_verification do
      allow_rules(:show?, :edit?)
    end

    render partial: "ledger/items/linked_objects/invoice", locals: { ledger_item: }

    expect(rendered).to include(sponsor_path(sponsor))
    expect(rendered).to include(edit_sponsor_path(sponsor))
  end

  it "doesn't link to the sponsor for people who can't see it" do
    without_partial_double_verification do
      allow_rules
    end

    render partial: "ledger/items/linked_objects/invoice", locals: { ledger_item: }

    expect(rendered).not_to include(sponsor_path(sponsor))
  end
end
