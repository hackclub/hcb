# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Public transactions list cache", type: :request do
  let(:event) { create(:event, is_public: true) }

  around do |example|
    original_cache = Rails.cache
    original_store = ActionController::Base.cache_store
    original_caching = ActionController::Base.perform_caching
    Rails.cache = ActionController::Base.cache_store = ActiveSupport::Cache::MemoryStore.new
    ActionController::Base.perform_caching = true
    example.run
  ensure
    Rails.cache = original_cache
    ActionController::Base.cache_store = original_store
    ActionController::Base.perform_caching = original_caching
  end

  before do
    map_transaction("ORG LEDGER TRANSACTION")
    map_transaction("CARD GRANT TRANSACTION", subledger: create(:subledger, event:))
  end

  def map_transaction(memo, subledger: nil)
    transaction = create(:canonical_transaction, memo:)
    create(:canonical_event_mapping, canonical_transaction: transaction, event:, subledger:)
  end

  def sign_in(user)
    allow_any_instance_of(SessionsHelper)
      .to receive(:find_current_session)
      .and_return(create(:user_session, user:, expiration_at: 1.hour.from_now))
  end

  def sign_out
    allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(nil)
  end

  def list(**params)
    get event_transactions_list_path(event, **params)
    expect(response).to have_http_status(:ok)
    response.body
  end

  it "caches the plain list for signed-out readers" do
    expect(list).to match(/org ledger transaction/i)
    map_transaction("LATER TRANSACTION")

    expect(list).not_to match(/later transaction/i)
  end

  it "doesn't serve the card grant transactions as the organization's ledger" do
    expect(list(subledger: 1)).to match(/card grant transaction/i)

    body = list
    expect(body).to match(/org ledger transaction/i)
    expect(body).not_to match(/card grant transaction/i)
  end

  it "doesn't serve the plain list as the card grant transactions" do
    list

    expect(list(subledger: 1)).to match(/card grant transaction/i)
  end

  it "doesn't carry one reader's params into another's list" do
    expect(list(unknown: "from-another-reader")).to include("from-another-reader")

    expect(list).not_to include("from-another-reader")
  end

  it "doesn't serve a signed-in viewer's filter menu to signed-out readers" do
    sign_in(create(:user))
    expect(list).to include("Add filter")

    sign_out
    expect(list).not_to include("Add filter")
  end

  it "still shows the filter menu to a signed-in viewer after a signed-out reader's visit" do
    expect(list).not_to include("Add filter")

    sign_in(create(:user))
    expect(list).to include("Add filter")
  end
end
