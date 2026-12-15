# frozen_string_literal: true

require "rails_helper"

RSpec.describe CardGrant::PreAuthorization, type: :model do
  it "analyzes the purchase in the background once submitted" do
    event = create(:event, :with_positive_balance)
    pre_authorization = create(:card_grant, event:, pre_authorization_required: true).pre_authorization
    pre_authorization.update!(product_url: "https://example.com")

    expect { pre_authorization.mark_submitted! }
      .to have_enqueued_job(described_class::AnalyzeJob).with(pre_authorization)
  end
end
