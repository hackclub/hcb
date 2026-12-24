# frozen_string_literal: true

require "rails_helper"

# Runs under the default Cuprite driver (js_errors: true), so it fails if any
# page on the admin layout throws while loading its JavaScript.
RSpec.describe "Admin layout", type: :system do
  let_it_be(:admin) { create(:user, :make_admin) }

  before do
    sign_in(admin)
    # The nav's task badges would otherwise call Airtable and other external services
    allow_any_instance_of(AdminController).to receive(:pending_task).and_return(0)
  end

  it "renders an admin page without JavaScript errors" do
    visit events_admin_index_path

    expect(page).to have_text("No organizations found.")
    expect(page).to have_css("#admin-logout-button")
  end
end
