# frozen_string_literal: true

json.partial! "api/v5/organizations/organization", organization: @organization
v5_permissions json, @organization, extra: {
  view_team_fields: { rule: :view_team_fields?, scope: "organizations:read" },
  create_sub_organization: { rule: :create_sub_organization?, scope: "organizations:write" },
  **v5_organization_permissions(@organization),
}
