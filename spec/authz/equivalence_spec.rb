# frozen_string_literal: true

require "rails_helper"

# Each policy's own spec, in spec/authz/equivalence/, checks it answers like
# its Pundit version. This checks no policy skipped a step of the conversion.
# See spec/support/authz_equivalence.rb.
RSpec.describe "Policies converted to Authz", type: :policy do
  AuthzEquivalence.converted_names.each do |name|
    it "#{name} has every step of the conversion" do
      expect(AuthzEquivalence.recipe_problem(name)).to be_nil
    end
  end
end
