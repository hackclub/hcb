# frozen_string_literal: true

SponsorPolicy = Authz::PunditFacade.for(Authz::SponsorPolicy) do
  def permitted_attributes
    attrs = [
      :name,
      :contact_email,
      :address_line1,
      :address_line2,
      :address_city,
      :address_state,
      :address_postal_code,
      :address_country,
      :id
    ]

    attrs << :event_id if user&.admin?

    attrs
  end
end
