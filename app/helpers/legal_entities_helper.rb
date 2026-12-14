# frozen_string_literal: true

module LegalEntitiesHelper
  # Renders the last four digits of a TIN, and only ever to the taxpayer themselves.
  # Admins and auditors get a redaction instead: nobody but the payee may see any
  # part of a TIN. `viewable` gates the call itself, not just the output, because
  # reading a masked TIN costs a request to TaxBandits.
  #
  # fs-exclude keeps the digits out of FullStory session replay entirely, rather
  # than fs-mask, which still records the element.
  def masked_tin_tag(tax_form, viewable:)
    masked = tax_form&.masked_tin if viewable

    tag.code(masked.presence || "hidden", class: "whitespace-nowrap fs-exclude")
  end

  # Whose tax information a recipient's payments are reported under, in words
  # they'd use: "your own tax information" or "Acme Inc.'s tax information".
  # Given a viewer who isn't that person (an admin, say), it names them instead.
  def tax_information_label(legal_entity, viewer: nil)
    if legal_entity.person?
      return "your own tax information" if viewer.nil? || legal_entity.users.include?(viewer)

      "#{legal_entity.name.presence || "the recipient"}'s personal tax information"
    else
      "#{legal_entity.name.presence || "your business"}'s tax information"
    end
  end

end
