# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Deletion request popover", type: :system do
  let(:organizer) { create(:user, email: "a.fairly.long.address.for.an.organizer@example-organization.com") }

  before do
    OrganizerPositionDeletionRequest.create!(organizer_position: create(:organizer_position, user: organizer), submitted_by: create(:user), reason: "Moved away")
    # The async badges would otherwise call Airtable and other external services
    allow_any_instance_of(AdminController).to receive(:pending_task).and_return(0)
    sign_in(create(:user, :make_admin))
    page.driver.resize(1440, 900)
    visit organizer_position_deletion_requests_path
  end

  def status_color(container)
    find("#{container} .admin-status", text: "Under review", wait: 10).evaluate_script("getComputedStyle(this).color")
  end

  # The popover renders outside `.admin-app`, where the table's styles live.
  it "colors the status like the table does" do
    table_color = status_color("table")
    click_link "Process"

    expect(status_color("#shared_popover")).to eq(table_color)
  end

  it "keeps a long email clear of its copy button" do
    click_link "Process"

    row = find("#shared_popover .details__row", text: "Organizer email", wait: 10)
    # Measured in one script, since the popover may still be sliding in
    gap = row.evaluate_script(<<~JS)
      this.querySelector("[data-controller=clipboard]").getBoundingClientRect().left -
        Math.max(...[...this.querySelector("a").getClientRects()].map(rect => rect.right))
    JS
    expect(gap).to be_positive
  end
end
