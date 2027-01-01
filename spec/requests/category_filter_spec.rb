# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Category filter", type: :request do
  let_it_be(:user) { create(:user) }
  let_it_be(:event) { create(:event, organizers: [user]) }
  let_it_be(:hcb) { create(:event, id: EventMappingEngine::EventIds::HACK_CLUB_BANK, organizers: [user]) }

  before_all do
    ["travel", "hcb-revenue", "stripe-service-fees", "stripe-fee-reimbursements"].each do |slug|
      TransactionCategory.find_or_create_by!(slug:)
    end
  end

  before do
    allow_any_instance_of(SessionsHelper)
      .to receive(:find_current_session)
      .and_return(create(:user_session, user:, expiration_at: 1.hour.from_now))
  end

  def category_options
    Nokogiri::HTML(response.body).css("[data-tabs-target='tab']#category a").map { |link| link.text.strip }
  end

  {
    "transactions list" => :event_transactions_list_path,
    "ledger"            => :event_ledger_path,
  }.each do |page, path|
    it "offers HCB's internal categories only on its own organization's #{page}" do
      get public_send(path, event)
      expect(category_options).to eq(["Travel"])

      get public_send(path, hcb)
      expect(category_options).to eq(["HCB Revenue", "Stripe fee reimbursements", "Stripe service fees", "Travel"])
    end
  end
end
