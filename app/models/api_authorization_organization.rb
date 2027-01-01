# frozen_string_literal: true

# An organization a user limited an ApiAuthorization to. Its sub-organizations
# are allowed too, including ones made later.
class ApiAuthorizationOrganization < ApplicationRecord
  belongs_to :api_authorization
  belongs_to :event

end
