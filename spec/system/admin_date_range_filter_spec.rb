# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin filter bar date range", type: :system do
  let(:user) { create(:user, :make_admin) }

  before do
    Flipper.enable(Admin::SidebarLayout::FLAG, user)

    # Admin layout pages throw "Identifier 'BK' has already been declared" under Cuprite, so use a
    # driver of our own with js_errors off (see admin_sidebar_collapse_spec.rb).
    Capybara.register_driver(:cuprite_admin_date_range) do |app|
      Capybara::Cuprite::Driver.new(
        app,
        window_size: [1400, 900],
        timeout: 15,
        process_timeout: 60,
        js_errors: false,
        url_whitelist: [/\Ahttp:\/\/127\.0\.0\.1:\d+\//],
      )
    end
    Capybara.current_driver = :cuprite_admin_date_range
    allow_any_instance_of(ApplicationController).to receive(:find_current_session)
      .and_return(create(:user_session, user:, expiration_at: 1.day.from_now, verified: true))
    allow_any_instance_of(AdminController).to receive(:pending_task).and_return(0)
  end

  it "submits dates typed into the menu with the filter bar's Search button" do
    visit "/admin/hcb_codes"
    click_on "Date"

    # The menu shows a copy of the picker outside the form
    find("input[name=start_date]", visible: true).fill_in(with: "2026-11-01")
    find("input[name=end_date]", visible: true).fill_in(with: "2026-11-30")
    find("body").send_keys(:escape)

    page.execute_script("document.querySelector('form.filter-form button[type=submit]').click()")

    expect(page).to have_current_path(/start_date=2026-11-01/)
    expect(page).to have_current_path(/end_date=2026-11-30/)
  end
end
