# frozen_string_literal: true

require "rails_helper"

RSpec.describe "GET /project_stats", type: :request do
  it "returns what a transparent org has raised" do
    event = create(:event, is_public: true)

    get "/project_stats", params: { slug: event.slug }

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to eq("raised" => 0)
  end

  {
    "a private org"                         => { is_public: false },
    "a transparent org in demo mode"        => { is_public: true, demo_mode: true },
    "a transparent org that isn't approved" => { is_public: true, aasm_state: "unapproved" },
  }.each do |name, attributes|
    it "404s for #{name}" do
      event = create(:event, **attributes)

      get "/project_stats", params: { slug: event.slug }

      expect(response).to have_http_status(:not_found)
    end
  end
end
