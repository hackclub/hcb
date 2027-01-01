# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Winter snow", type: :system do
  before do
    allow(Date).to receive(:today).and_return(Date.new(2026, 12, 24))
    user = create(:user)
    user.update_column(:seasonal_themes_enabled, true)
    sign_in(user)
  end

  it "fills the viewport on desktop and is skipped on phones" do
    visit root_path

    canvas = find("[data-react-class='holiday/Snow'] canvas", visible: :all)
    expect(canvas.evaluate_script("[this.offsetWidth, this.offsetHeight]")).to eq(evaluate_script("[document.documentElement.clientWidth, window.innerHeight]"))

    page.driver.resize(390, 740)
    expect(page).to have_no_css("[data-react-class='holiday/Snow'] canvas", visible: :all)
  end
end
