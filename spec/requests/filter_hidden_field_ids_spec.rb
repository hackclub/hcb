# frozen_string_literal: true

require "rails_helper"

# Each filter form carries the rest of the query string along in hidden fields.
# Names have to repeat for the forms to submit; ids can't.
RSpec.describe "Filter form hidden field ids", type: :request do
  let_it_be(:user) { create(:user) }
  let_it_be(:event) { create(:event, organizers: [user]) }
  let_it_be(:tag) { create(:tag, event:, label: "Snacks") }

  before do
    allow_any_instance_of(SessionsHelper)
      .to receive(:find_current_session)
      .and_return(create(:user_session, user:, expiration_at: 1.hour.from_now))
  end

  def hidden_inputs
    Nokogiri::HTML(response.body).css("input[type='hidden']")
  end

  def repeated_hidden_ids
    ids = Nokogiri::HTML(response.body).css("[id]").pluck("id").tally
    hidden_inputs.pluck("id").compact.uniq.select { |id| ids[id] > 1 }
  end

  it "aren't repeated on a filtered transactions list" do
    get event_transactions_list_path(event, tag: tag.label, direction: "expenses", page: 1)

    expect(hidden_inputs.pluck("name").count("direction")).to eq(2)
    expect(hidden_inputs.pluck("name").count("tag")).to eq(3)
    expect(repeated_hidden_ids).to be_empty
  end

  it "aren't repeated on a searched invoices page" do
    get event_invoices_path(event, page: 1, q: "x")

    expect(hidden_inputs.pluck("name").count("page")).to eq(2)
    expect(repeated_hidden_ids).to be_empty
  end
end
