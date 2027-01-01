# frozen_string_literal: true

# spec/api/v5/lint_spec.rb checks that only the allowed route forms are used.
namespace :api do
  namespace :v5, defaults: { format: :json } do
    # Keep this last: it answers every path no other route matches.
    match "*path", to: "not_found#show", via: :all
  end
end
