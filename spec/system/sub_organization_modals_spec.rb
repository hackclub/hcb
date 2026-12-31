# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Sub-organizations page modals", type: :system do
  let_it_be(:manager) { create(:user) }
  let_it_be(:parent) { create(:event) }
  let_it_be(:sub_organization) { create(:event, parent:) }

  before do
    parent.config.update!(subevent_plan: Event::Plan::Standard.name)
    create(:organizer_position, user: manager, event: parent, role: :manager, first_time: false)

    sign_in(manager)
    visit event_sub_organizations_path(parent, view: "grid")
  end

  # `control` is the field the browser picks for a label
  def label_in_own_form?(text)
    find("label", text:).evaluate_script("this.control?.form === this.closest('form')")
  end

  it "points the project name label at the sub-organization form" do
    click_on "Create a sub-organization"

    expect(label_in_own_form?("Project name")).to be(true)
  end

  it "points the tag name label at the tag form, and tags the sub-organization it was opened from" do
    click_on "+ Add tag"
    click_on "Create tag"

    expect(label_in_own_form?("Tag name")).to be(true)

    within "#create_scoped_tag_form" do
      fill_in "Tag name", with: "Chapter"
      click_on "Create"
    end

    expect(page).to have_text("Sub-organization tag created")
    expect(sub_organization.scoped_tags.pluck(:name)).to eq(["Chapter"])
  end
end
