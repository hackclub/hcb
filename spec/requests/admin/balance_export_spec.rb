# frozen_string_literal: true

require "rails_helper"

# The organizations table's "Export balances" form posts to two endpoints, the
# second through a button's `formaction`. Without Turbo nothing sends the
# page's X-CSRF-Token header, so the token in the form has to be good for both.
RSpec.describe "Admin balance exports", type: :request do
  let_it_be(:admin) { create(:user, :make_admin) }

  before do
    admin_session = create(:user_session, user: admin, verified: true, expiration_at: 1.hour.from_now)
    allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(admin_session)
    Flipper.enable(Admin::SidebarLayout::FLAG, admin)
  end

  around do |example|
    ActionController::Base.allow_forgery_protection = true
    example.run
  ensure
    ActionController::Base.allow_forgery_protection = false
  end

  def export_form_token
    get "/admin/events"

    Capybara.string(response.body)
            .find("form[action='#{request_balance_export_admin_index_path}']", visible: :all)
            .find("input[name='authenticity_token']", visible: :all)
            .value
  end

  [
    [:request_balance_export_admin_index_path, Export::Event::Balances],
    [:request_canonical_transaction_balance_export_admin_index_path, Export::Event::CanonicalTransactionBalances],
  ].each do |path_helper, export_class|
    it "accepts the form's token at #{path_helper}" do
      token = export_form_token

      # The app's null_session strategy would still run the action, so check
      # the verification itself.
      expect_any_instance_of(AdminController).not_to receive(:handle_unverified_request)

      expect do
        post public_send(path_helper), params: { authenticity_token: token, end_date: "2026-06-30" }
      end.to change(export_class, :count).by(1)
    end
  end

  it "still refuses a post without a valid token" do
    expect_any_instance_of(AdminController).to receive(:handle_unverified_request).and_call_original

    post request_canonical_transaction_balance_export_admin_index_path, params: { authenticity_token: "forged", end_date: "" }
  end
end
