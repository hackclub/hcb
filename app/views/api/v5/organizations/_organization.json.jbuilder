# frozen_string_literal: true

role = v5_organization_role(organization)

json.id organization.public_id
json.object "organization"
v5_fields json, organization, :name, :slug
v5_field(json, organization, :short_name) { organization[:short_name].presence }
v5_field(json, organization, :description) { organization.description.presence }
v5_field(json, organization, :website) { organization.website.presence }
v5_fields json, organization, :country, :category
v5_field json, organization, :is_public, as: :transparent
v5_field json, organization, :is_indexable, as: :indexable
v5_field(json, organization, :public_message) { organization.public_message.presence }
v5_field json, organization, :demo_mode
v5_field json, organization, :financially_frozen, as: :frozen
v5_field(json, organization, :hidden_at, as: :hidden) { organization.hidden? }
v5_expand json, organization, :parent, organization.parent
v5_file json, :logo, organization.logo, record: organization, field: :logo
v5_file json, :background_image, organization.background_image, record: organization, field: :background_image
v5_file json, :donation_header_image, organization.donation_header_image, record: organization, field: :donation_header_image
v5_field(json, organization, :donation_page_url) { start_donation_donations_url(organization) }
v5_file json, :card_logo, organization.stripe_card_logo, record: organization, field: :stripe_card_logo
v5_field(json, organization, :balance_cents) { organization.balance_available_v2_cents }
if role
  v5_field(json, organization, :role) { role.name }
  v5_field(json, organization, :role_inherited) { role.inherited }
  v5_field(json, organization, :position) { role.position }
end
v5_field(json, organization, :features) { organization.api_features }
v5_field(json, organization, :plan_name) { organization.plan.label }
v5_field(json, organization, :fee_rate) { organization.revenue_fee.to_s }
v5_field(json, organization, :scoped_tag_ids) { organization.event_scoped_tags_events.map { |link| v5_public_id(Event::ScopedTag, link.event_scoped_tag_id) } }
v5_field(json, organization, :address) { organization.address.presence }
v5_field(json, organization, :contact_email) { organization.config.contact_email.presence }
v5_field(json, organization, :generate_monthly_announcement, as: :monthly_announcement) { organization.config.generate_monthly_announcement }
v5_field json, organization, :created_at
v5_field(json, organization, :web_url) { event_url(organization) }
