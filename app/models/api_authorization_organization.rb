# frozen_string_literal: true

# An organization a user limited an ApiAuthorization to. Its sub-organizations
# are allowed too, including ones made later.
# == Schema Information
#
# Table name: api_authorization_organizations
#
#  id                   :bigint           not null, primary key
#  created_at           :datetime         not null
#  updated_at           :datetime         not null
#  api_authorization_id :bigint           not null
#  event_id             :bigint           not null
#
# Indexes
#
#  index_api_authorization_organizations_on_event_id  (event_id)
#  index_api_authorization_organizations_uniquely     (api_authorization_id,event_id) UNIQUE
#
# Foreign Keys
#
#  fk_rails_...  (api_authorization_id => api_authorizations.id)
#  fk_rails_...  (event_id => events.id)
#
class ApiAuthorizationOrganization < ApplicationRecord
  belongs_to :api_authorization
  belongs_to :event

end
