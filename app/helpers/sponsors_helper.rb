# frozen_string_literal: true

module SponsorsHelper
  # The organization's other contacts, for `duplicate_contact_controller.js` to
  # compare a contact form's name and email against. Leaves out the contact
  # itself when editing one, which would otherwise match its own details.
  #
  # Admins can create a contact without an organization and pick one in the
  # form; there's nothing to compare against until they do.
  def duplicate_contact_candidates(sponsor)
    return [] if sponsor.event.nil?

    sponsor.event.sponsors.where.not(id: sponsor.id).select(:id, :name, :contact_email, :slug).map do |contact|
      { id: contact.id, name: contact.name, contact_email: contact.contact_email, url: sponsor_path(contact) }
    end
  end
end
