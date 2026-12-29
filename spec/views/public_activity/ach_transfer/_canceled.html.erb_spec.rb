# frozen_string_literal: true

require "rails_helper"

RSpec.describe "public_activity/ach_transfer/_canceled" do
  let(:canceler) { create(:user, full_name: "Casey Canceler") }
  let(:event) { create(:event) }
  let(:ach_transfer) do
    create(:canonical_pending_transaction, amount_cents: 1000, event:, fronted: true)
    create(:ach_transfer, event:, aasm_state: :rejected)
  end
  let(:activity) { PublicActivity::Activity.create!(trackable: ach_transfer, key: "ach_transfer.canceled", owner: canceler, event_id: event.id) }

  before do
    def view.current_user = nil
  end

  def render_activity(current_user:)
    render partial: "public_activity/ach_transfer/canceled", locals: { activity:, p: {}, current_user: }
    Nokogiri::HTML(rendered).text.squish
  end

  it "names whoever canceled the transfer" do
    expect(render_activity(current_user: nil)).to start_with("Casey Canceler canceled a #{ach_transfer.amount_money.format} ACH transfer to #{ach_transfer.recipient_name} from #{event.name}")
  end

  it "says \"You\" to whoever canceled it" do
    expect(render_activity(current_user: canceler)).to start_with("You canceled a")
  end
end
