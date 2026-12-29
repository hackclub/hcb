# frozen_string_literal: true

module SearchService
  class Authorizer
    def initialize(results, user)
      @results = results
      @user = user
    end

    def run
      @results.filter { |result| Authz.for(@user).allowed_to?(:show?, result) }
    end

  end
end
