# frozen_string_literal: true

# spec/api/v5/lint_spec.rb checks that only the allowed route forms are used.
namespace :api do
  namespace :v5, defaults: { format: :json } do
    get "openapi.json", to: "openapi#retrieve"

    resource :token, only: [:show], controller: "token" do
      post :revoke
    end
    resources :events, only: [:index]
    resources :uploads, only: [:show, :create]
    resources :exports, only: [:index, :show, :create]
    resources :tags, only: [:index, :show, :create, :update, :destroy]

    # See spec/support/api/v5/fixture_resource.rb
    if Rails.env.test?
      resources :fixtures, only: [:index, :show, :create] do
        collection { post :pay }
        member { post :archive }
      end
    end

    # Keep this last: it answers every path no other route matches.
    match "*path", to: "not_found#show", via: :all
  end
end
