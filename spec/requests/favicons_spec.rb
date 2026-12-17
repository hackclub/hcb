# frozen_string_literal: true

require "rails_helper"

# The layout links /favicon-<environment>-<size>.png. If that file is missing,
# the browser's request for it falls through to EventsController#show ("/:id"),
# which redirects with "We couldn't find that organization!" and so sweeps
# whatever flash the page it came from was about to show.
RSpec.describe "Favicons", type: :request do
  it "has the favicons the layout links for every environment" do
    environments = Rails.root.glob("config/environments/*.rb").map { |file| file.basename(".rb").to_s }

    environments.product(%w[16x16 32x32]).each do |environment, size|
      expect(Rails.public_path.join("favicon-#{environment}-#{size}.png")).to exist
    end
  end

  it "serves this environment's favicon as a file, not through the app" do
    get "/favicon-#{Rails.env}-32x32.png"

    expect(response).to have_http_status(:ok)
    expect(response.media_type).to eq("image/png")
  end
end
