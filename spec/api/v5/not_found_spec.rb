# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Unknown v5 API paths", type: :request do
  %i[get post patch put delete].each do |verb|
    it "answers #{verb.upcase} with a 404" do
      public_send(verb, "/api/v5/nope/nested")

      expect(response).to be_v5_error(404, "not_found")
    end
  end

  it "doesn't check credentials" do
    get "/api/v5/nope", headers: { "Authorization" => "Bearer nope" }

    expect(response).to be_v5_error(404, "not_found")
  end

  it "varies by credentials" do
    get "/api/v5/nope"

    expect(response.headers["Vary"]).to include("Authorization")
    expect(response.headers["Cache-Control"]).to eq("public, no-cache")
  end

  it "answers in JSON whatever the format or body" do
    get "/api/v5/nope.xml"
    expect(response).to be_v5_error(404, "not_found")

    post "/api/v5/nope", params: "{", headers: { "Content-Type" => "application/json" }
    expect(response).to be_v5_error(404, "not_found")
  end
end
