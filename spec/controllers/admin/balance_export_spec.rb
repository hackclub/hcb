# frozen_string_literal: true

require "rails_helper"

# The organizations table's "Export balances" form has one date field and a
# button per export, the second switching endpoint with `formaction`.
RSpec.describe AdminController, type: :controller do
  include SessionSupport
  render_views

  before do
    admin = create(:user, :make_admin)
    Flipper.enable(Admin::SidebarLayout::FLAG, admin)
    create_session(admin, verified: true)
  end

  def export_form
    # visible: :all, as it sits in a closed <details>.
    Capybara.string(response.body).find("form[action='#{request_balance_export_admin_index_path}']", visible: :all)
  end

  it "posts the date to the balances export, or to the canonical one with formaction" do
    get :events

    expect(export_form["method"]).to eq("post")
    expect(export_form).to have_field("end_date", type: "date", visible: :all)
    expect(export_form.find_button("All transactions", visible: :all)["formaction"]).to be_nil
    expect(export_form.find_button("Settled canonical only", visible: :all)["formaction"]).to eq(request_canonical_transaction_balance_export_admin_index_path)
  end

  {
    request_balance_export: Export::Event::Balances,
    request_canonical_transaction_balance_export: Export::Event::CanonicalTransactionBalances,
  }.each do |action, export_class|
    describe "##{action}" do
      it "queues a #{export_class.name} as of the chosen date" do
        expect do
          post action, params: { end_date: "2026-06-30" }
        end.to change(export_class, :count).by(1)

        expect(export_class.last.end_date.to_date).to eq(Date.new(2026, 6, 30))
        expect(flash[:success]).to be_present
      end
    end
  end
end
