# frozen_string_literal: true

require "rails_helper"

RSpec.describe "The admin redesign's shared document drop zone", type: :system do
  let_it_be(:admin) { create(:user, :make_admin) }

  before do
    Flipper.enable(Admin::SidebarLayout::FLAG, admin)
    sign_in(admin)
    # The admin nav's async badges would otherwise call Airtable and other external services
    allow_any_instance_of(AdminController).to receive(:pending_task).and_return(0)
  end

  it "shows the picked file and removes it again" do
    # The first admin nav render (the lazily loaded sidebar frame `visit` waits on) can take a few
    # seconds when this spec runs first and its views aren't compiled yet.
    using_wait_time(10) { visit new_document_path }

    find("input[type=file][name='document[file]']", visible: :all).set(Rails.root.join("spec/fixtures/files/receipt.png"))

    chosen = find("[data-new-document-target=chosen]")
    expect(chosen).to have_text("receipt.png")
    expect(page).to have_no_css("[data-new-document-target=empty]")
    expect(find_field("Name").value).to eq("Receipt")

    within(chosen) { click_button "Remove" }

    expect(page).to have_css("[data-new-document-target=empty]", text: "Choose a file")
    expect(page).to have_no_css("[data-new-document-target=chosen]")
    expect(evaluate_script("document.querySelector(\"input[name='document[file]']\").files.length")).to eq(0)
  end
end
