# frozen_string_literal: true

require "rails_helper"

# Picking a file names the document after it, unless it already has a name
# (new_document_controller.js, shared with the admin form for common documents).
RSpec.describe "Organization document form", type: :system do
  let(:admin) { create(:user, :make_admin) }
  let(:event) { create(:event) }

  before { sign_in(admin) }

  it "names a new document after the picked file" do
    visit new_document_path(event_id: event.slug)

    attach_file "File", file_fixture("receipt.png")

    expect(page).to have_field("Name", with: "Receipt")
  end

  it "keeps a name typed before picking the file" do
    visit new_document_path(event_id: event.slug)

    fill_in "Name", with: "Bylaws"
    attach_file "File", file_fixture("receipt.png")

    expect(page).to have_field("Name", with: "Bylaws")
  end

  it "keeps an existing document's name when a new file is picked" do
    document = Document.create!(name: "Fiscal sponsorship agreement", user: admin, event:,
                                file: { io: file_fixture("receipt.png").open, filename: "receipt.png" })
    visit edit_document_path(document)

    attach_file "File", file_fixture("receipt.csv")

    expect(page).to have_field("Name", with: "Fiscal sponsorship agreement")
  end
end
