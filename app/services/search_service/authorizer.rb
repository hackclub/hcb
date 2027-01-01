# frozen_string_literal: true

module SearchService
  class Authorizer
    def initialize(results, user)
      @results = results
      @user = user
    end

    def run
      @results.filter { |result| Authz.for(@user).allowed_to?(rule_for(result), result) }
    end

    private

    # A card result links to the card's page.
    def rule_for(result) = result.is_a?(StripeCard) ? :view_card_page? : :show?

  end
end
