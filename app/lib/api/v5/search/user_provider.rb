# frozen_string_literal: true

module Api
  module V5
    module Search
      # Finds people the way users.list does: by their whole email address, among
      # those whose address the caller can see already.
      module UserProvider
        module_function

        def scope = "users:read"
        def model = User
        def search(relation, query) = relation.where(email: query.strip.downcase)
        def title(user, _view) = user.api_name
        def organization(_user) = nil
      end
    end
  end
end
