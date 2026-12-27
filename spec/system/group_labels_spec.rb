# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Group and widget labels", type: :system do
  let_it_be(:user) { create(:user, birthday: nil) }
  let_it_be(:event) { create(:event) }

  before_all do
    create(:organizer_position_invite, :accepted, event:, user:, role: :manager)
  end

  before do
    sign_in(user)
  end

  it "names the announcement editor after its label, which focuses it" do
    visit event_announcements_new_path(event)

    editor = find("[data-tiptap-target='editor'] [contenteditable='true']")
    expect(editor["role"]).to eq("textbox")
    expect(find(id: editor["aria-labelledby"])).to have_text("Content")

    find("label", exact_text: "Content").click
    expect(page).to have_css("[contenteditable='true']:focus")
  end

  it "focuses the month from the birthday label and keeps the three selects in a row" do
    stub_intl_tel_input
    visit my_settings_path

    find("label", exact_text: "Birthday").click
    month = find("select[aria-label='Month']")
    expect(month).to match_css(":focus")

    tops = all("select[name^='user[birthday']").map { |select| select.evaluate_script("this.getBoundingClientRect().top") }
    expect(tops.uniq.size).to eq(1)
  end
end
