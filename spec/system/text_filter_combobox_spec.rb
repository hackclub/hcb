# frozen_string_literal: true

require "rails_helper"

# The text inputs that filter a list with the `text-filter` Stimulus controller.
# Each is a combobox whose `aria-controls` names its listbox, which is also how
# the controller finds the list to filter.
RSpec.describe "Text filter comboboxes", type: :system do
  let_it_be(:event) { create(:event) }
  let_it_be(:manager) { create(:user, full_name: "Morgan Manager") }

  before_all do
    create(:organizer_position, user: manager, event:, role: :manager, first_time: false)
  end

  before { sign_in(manager) }

  # What a screen reader resolves `aria-controls` to: the element with that id
  def controlled_listbox(field)
    field.evaluate_script(<<~JS)
      (() => {
        const listbox = document.getElementById(this.getAttribute("aria-controls"))
        return listbox && { role: listbox.getAttribute("role"), visible: listbox.checkVisibility() }
      })()
    JS
  end

  def expect_to_control_a_visible_listbox(field)
    expect(controlled_listbox(field)).to eq("role" => "listbox", "visible" => true)
  end

  {
    "ACH transfer" => {
      model: "AchTransfer", path: :new_event_ach_transfer_path, scope: "ach_transfer",
      attributes: { bank_name: "First Hack Bank", routing_number: "021000021", account_number: "123456789" },
    },
    "wire"         => {
      model: "Wire", path: :new_event_wire_path, scope: "wire",
      attributes: {
        bic_code: "DEUTDEFF", account_number: "DE89370400440532013000", address_line1: "1 Hauptstrasse",
        address_city: "Berlin", address_postal_code: "10115", recipient_country: "DE",
      },
    },
    "check"        => {
      model: "IncreaseCheck", path: :new_event_increase_check_path, scope: "increase_check",
      attributes: { address_line1: "15 Falls Road", address_city: "Shelburne", address_state: "VT", address_zip: "05482" },
    },
  }.each do |form, config|
    describe "saved recipients on the #{form} form" do
      let(:name_field) { find_field("#{config[:scope]}_recipient_name") }

      context "with saved recipients" do
        let!(:fiona) { create(:payment_recipient, event:, payment_model: config[:model], name: "Fiona Hackworth", email: "fiona@example.com", **config[:attributes]) }
        let!(:orpheus) { create(:payment_recipient, event:, payment_model: config[:model], name: "Orpheus Dino", email: "orpheus@example.com", **config[:attributes]) }

        before { visit send(config[:path], event) }

        it "filters the list as you type and picks the first match on Enter" do
          expect(name_field["aria-expanded"]).to eq("false")

          name_field.click
          expect(page).to have_button("Fiona Hackworth").and have_button("Orpheus Dino")
          expect(name_field["aria-expanded"]).to eq("true")
          expect_to_control_a_visible_listbox(name_field)

          name_field.send_keys("orph")
          expect(page).to have_no_button("Fiona Hackworth")
          expect(page).to have_button("Orpheus Dino")

          name_field.send_keys(:enter)
          expect(page).to have_field("#{config[:scope]}_recipient_name", with: "Orpheus Dino")
          expect(find("input[name='#{config[:scope]}[payment_recipient_id]']", visible: :hidden).value).to eq(orpheus.hashid)
        end
      end

      context "without saved recipients" do
        before { visit send(config[:path], event) }

        it "is a plain text field" do
          expect(name_field["role"]).to be_nil
          expect(name_field["aria-controls"]).to be_nil
          expect(name_field["aria-expanded"]).to be_nil
        end
      end
    end
  end

  describe "tags on the new sub-organization form" do
    let_it_be(:chapter) { event.subevent_scoped_tags.create!(name: "Chapter") }
    let_it_be(:region) { event.subevent_scoped_tags.create!(name: "Region") }
    let(:tag_field) { find_field("scoped_tag_name") }

    before do
      event.config.update!(subevent_plan: Event::Plan::Standard.name)
      visit event_sub_organizations_path(event)
      click_on "Create a sub-organization"
    end

    it "filters the tags as you type and picks the first match on Enter" do
      expect(tag_field["aria-expanded"]).to eq("false")

      tag_field.click
      expect(page).to have_button("Chapter").and have_button("Region")
      expect_to_control_a_visible_listbox(tag_field)

      tag_field.send_keys("reg")
      expect(page).to have_no_button("Chapter")
      expect(page).to have_button("Region")

      tag_field.send_keys(:enter)
      expect(page).to have_css(".badge", text: "Region")
      expect(find("input[name='scoped_tags[]']", visible: :hidden).value).to eq(region.id.to_s)
    end

    it "keeps a tag created from the menu after the menu is closed and reopened" do
      tag_field.click
      tag_field.send_keys("Camp")
      click_on 'Create tag "Camp"'
      expect(page).to have_button("Camp")
      expect_to_control_a_visible_listbox(tag_field)

      find("label", text: "Project name").click
      expect(page).to have_no_button("Camp")

      tag_field.click
      expect(page).to have_button("Camp").and have_button("Chapter")
      expect(page).to have_css("#scoped_tag_results", count: 1, visible: :all)
    end
  end

  describe "reimbursement reviewers in organization settings" do
    let_it_be(:avery) { create(:user, full_name: "Avery Lee") }
    let(:search_field) { find_field("reimbursement_reviewer_search") }

    before_all { create(:organizer_position, user: avery, event:, role: :manager, first_time: false) }

    before { visit edit_event_path(event, tab: "reimbursements") }

    it "filters the managers as you type, and Enter doesn't submit the settings form" do
      expect_to_control_a_visible_listbox(search_field)

      search_field.send_keys("aver")
      within "#reimbursement_reviewer_options" do
        expect(page).to have_text("Avery Lee")
        expect(page).to have_no_text("Morgan Manager")
      end

      search_field.send_keys(:enter)
      expect(page).to have_current_path(edit_event_path(event, tab: "reimbursements"))
      expect(page).to have_field("reimbursement_reviewer_search", with: "aver")
    end
  end
end
