# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Tag forms", type: :system do
  let_it_be(:user) { create(:user) }
  let_it_be(:event) { create(:event, :with_positive_balance) }

  before do
    create(:organizer_position_invite, :accepted, event:, user:)
    event.organizer_positions.find_by!(user:).update!(first_time: false)
    sign_in(user)
  end

  # The nav has a "Create tag" modal on every page, so the settings page's own
  # forms have to share the page with it
  context "on the tags settings page" do
    let!(:tags) { create_list(:tag, 2, event:) }

    before { visit edit_event_path(event, tab: "tags") }

    it "points the new tag form's labels at its own fields" do
      within "#tags_settings" do
        find("label", exact_text: "Name").click
        expect(page).to have_css("[name=label]:focus")

        find("label", exact_text: "Emoji").click
        expect(page).to have_css("[name=emoji]:focus")
      end
    end

    it "gives every tag form its own ids" do
      forms = page.all("form[action*='/tags']", visible: :all)
      expect(forms.size).to eq(tags.size + 2)

      ids = page.evaluate_script(<<~JS)
        [...document.querySelectorAll("form[action*='/tags']")]
          .flatMap(form => [form, ...form.querySelectorAll("input")])
          .map(element => element.getAttribute("id")).filter(Boolean)
      JS
      expect(ids.tally.select { |_, count| count > 1 }).to be_empty
    end
  end

  it "adds a tag created from a transaction's menu to that transaction" do
    visit event_transactions_path(event)
    find("tr", text: "TEST DONATION").hover
    find(".add-tag-badge").click
    click_on "Create tag"

    # Typing in the emoji field opens a picker over the rest of the form
    execute_script("document.querySelector('#create_tag [name=emoji]').value = '🛬'")
    within "#create_tag" do
      fill_in "Tag name", with: "Travel"
      click_on "Create"
    end

    expect(page).to have_css(".tx-tag", text: "Travel")
    expect(event.tags.sole.ledger_items).to contain_exactly(event.canonical_transactions.sole.ledger_item)
  end
end
