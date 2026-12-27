# frozen_string_literal: true

require "rails_helper"

# The raw transaction and card design lists open their "new" forms in a modal
# (admin/_form_modal_link) whose lazy frame loads the form page.
RSpec.describe AdminController, type: :controller do
  include SessionSupport
  render_views

  before do
    admin = create(:user, :make_admin)
    Flipper.enable(Admin::SidebarLayout::FLAG, admin)
    create_session(admin, verified: true)
  end

  [
    [:raw_transactions, :raw_transaction_new, "raw_transaction_new", :raw_transaction_new_admin_index_path],
    [:stripe_card_personalization_designs, :stripe_card_personalization_design_new, "stripe_card_personalization_design_new", :stripe_card_personalization_design_new_admin_index_path],
  ].each do |list, form, frame_id, path_helper|
    describe "##{list}" do
      it "opens the new form in a modal with a lazy frame" do
        get list

        page = Capybara.string(response.body)
        src = public_send(path_helper)

        expect(page).to have_css(%(a[href="#{src}"][data-modal="#{frame_id}_modal"]))
        expect(page).to have_css(%(dialog##{frame_id}_modal turbo-frame##{frame_id}[src="#{src}"][loading="lazy"]), visible: :all)
      end
    end

    describe "##{form}" do
      it "answers the modal's frame request with the matching frame" do
        request.headers["Turbo-Frame"] = frame_id

        get form

        page = Capybara.string(response.body)

        expect(response).to have_http_status(:ok)
        expect(page).to have_css("turbo-frame##{frame_id} form")
        expect(page).to have_css("turbo-frame##{frame_id} a[data-modal-close]", text: "Cancel")
      end
    end
  end

  it "gives the modal's bank account select its own id, apart from the list filter's" do
    get :raw_transaction_new

    page = Capybara.string(response.body)

    expect(page).to have_css("select#raw_transaction_unique_bank_identifier[name='unique_bank_identifier']")
    expect(page).to have_css("label[for='raw_transaction_unique_bank_identifier']", text: "Bank account")
    expect(page).to have_no_css("select#unique_bank_identifier")
  end
end
