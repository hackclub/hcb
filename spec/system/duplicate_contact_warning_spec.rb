# frozen_string_literal: true

require "rails_helper"

# A contact is also a Stripe customer, so a second one for the same sponsor
# splits their invoice history. The contact forms warn when the typed name or
# email matches another of the organization's contacts, but don't block: the
# organizer may really mean a different contact.
RSpec.describe "Duplicate contact warning", type: :system do
  let(:event) { create(:event) }
  let(:manager) { create(:user) }
  let(:raviga) { create(:sponsor, event:, name: "Raviga Capital", contact_email: "peter@raviga.example") }
  let(:hooli) { create(:sponsor, event:, name: "Hooli", contact_email: "gavin@hooli.example") }

  before do
    allow_any_instance_of(Sponsor).to receive(:create_stripe_customer).and_return(true)
    create(:organizer_position, user: manager, event:, role: :manager, first_time: false)
    raviga
    hooli
    # Another organization's contact with the same details isn't a duplicate
    create(:sponsor, name: "Raviga Capital", contact_email: "peter@raviga.example")

    allow_any_instance_of(SessionsHelper)
      .to receive(:find_current_session)
      .and_return(create(:user_session, user: manager))
  end

  describe "invoice form" do
    before do
      visit new_event_invoice_path(event)
      find("#invoice_sponsor_id").find("option[value='']").select_option # New contact…
    end

    it "warns about a matching name or email without blocking" do
      fill_in "invoice_sponsor_attributes_name", with: "  raviga   CAPITAL "

      expect(page).to have_text("There's already a contact named Raviga Capital (peter@raviga.example). Pick them from the list above to invoice them again.")
      expect(page).to have_link("Raviga Capital", href: sponsor_path(raviga))

      fill_in "invoice_sponsor_attributes_contact_email", with: "Peter@raviga.example"

      expect(page).to have_text("Raviga Capital (peter@raviga.example) is already a contact.")

      # The name and the email match different contacts: link to both
      fill_in "invoice_sponsor_attributes_contact_email", with: "gavin@hooli.example"

      expect(page).to have_text("There's already a contact named Raviga Capital, and this email already belongs to Hooli.")
      expect(page).to have_link("Raviga Capital", href: sponsor_path(raviga))
      expect(page).to have_link("Hooli", href: sponsor_path(hooli))

      fill_in "invoice_sponsor_attributes_name", with: "Pied Piper"

      expect(page).to have_text("This email already belongs to Hooli.")

      fill_in "invoice_sponsor_attributes_contact_email", with: "richard@piedpiper.example"

      expect(page).to have_no_text("already")
      expect(page).to have_field("invoice_sponsor_attributes_name", with: "Pied Piper")
    end

    it "doesn't report the selected contact as a duplicate of itself" do
      select "Raviga Capital", from: "invoice_sponsor_id"

      expect(page).to have_field("invoice_sponsor_attributes_id", with: raviga.id.to_s, type: :hidden)
      expect(page).to have_no_text("already")
    end
  end

  describe "contact form" do
    it "warns on the new contact form" do
      visit new_sponsor_path(event_id: event.id)
      fill_in "sponsor_contact_email", with: "peter@raviga.example"

      expect(page).to have_text("This email already belongs to Raviga Capital.")
      expect(page).to have_link("Raviga Capital", href: sponsor_path(raviga))
    end

    it "doesn't match the contact being edited" do
      visit edit_sponsor_path(raviga)
      fill_in "sponsor_name", with: "Raviga Capital "

      expect(page).to have_no_text("already")
    end
  end
end
