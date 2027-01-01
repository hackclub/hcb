# frozen_string_literal: true

json.id user.public_id
json.object "user"
# Never User#name or an initials picture, which fall back to the email address
v5_field json, user, :api_name, as: :name
v5_file json, :avatar, user.profile_picture, record: user, field: :profile_picture, variant: :avatar
v5_field json, user, :hcb_staff
v5_fields json, user, :email, :full_name
v5_field(json, user, :preferred_name) { user.preferred_name.presence }
v5_field(json, user, :phone_number) { user.phone_number.presence }
v5_field(json, user, :phone_number_verified) { user.phone_number_verified? }
v5_field json, user, :birthday
if user == policy_user
  cardholder = user.stripe_cardholder
  if cardholder.nil?
    json.billing_address nil
  else
    v5_group(json, cardholder, :stripe_billing_address_line1, as: :billing_address) do
      %i[line1 line2 city state postal_code country].each { |key| json.set! key, cardholder.public_send(:"stripe_billing_address_#{key}").presence }
      json.default cardholder.default_billing_address?
    end
  end
end
v5_fields json, user, :seasonal_themes_enabled, :staff_role, :discord_linked, :notification_settings
v5_field(json, user, :card_locking_status, as: :card_locking) { user.card_locking_status(within: api_access.allowed_event_ids) }
v5_field(json, user, :task_summary) { Api::V5::TaskSummary.for(user, within: api_access.allowed_event_ids) }
v5_field json, user, :created_at
