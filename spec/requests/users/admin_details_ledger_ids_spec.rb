# frozen_string_literal: true

require "rails_helper"

RSpec.describe "A user's admin details give each ledger row its own ids", type: :request do
  include_context "card locking charges"

  let(:admin) { create(:user, :make_admin) }

  before do
    allow_any_instance_of(SessionsHelper)
      .to receive(:find_current_session)
      .and_return(create(:user_session, user: admin, expiration_at: 1.hour.from_now))
  end

  # A <template>'s contents aren't in the document until a script clones them.
  def ids(html = response.body)
    Nokogiri::HTML5(html).css("[id]").reject { |element| element.ancestors("template").any? }.map { |element| element[:id] }
  end

  def duplicate_ids(...)
    ids(...).tally.select { |_id, count| count > 1 }.keys
  end

  it "doesn't repeat a charge's ids between a user's missing receipts and Stripe transactions" do
    charge = create_settled_card_charge(user:, settled_at: 1.day.ago)
    charge.tags << create(:tag, event:)

    panels = %w[admin_details_missing_receipts admin_details_stripe_transactions].map do |panel|
      get public_send(:"#{panel}_user_path", user)
      expect(response).to have_http_status(:ok)
      frame = response.parsed_body.at_css("turbo-frame##{panel}")
      expect(frame.css("tr.transaction").size).to eq(1)
      frame.to_html
    end

    # Both panels load into the one page, so the charge's row is on it twice.
    expect(duplicate_ids(panels.join)).to be_empty
  end
end
