# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Page title escaping", type: :request do
  it "does not double-escape ampersands in organization page titles" do
    event = create(:event, is_public: true, name: "Bikes & Bots")

    get event_path(event)

    expect(response).to have_http_status(:ok)
    doc = Nokogiri::HTML(response.body)
    expect(doc.at_css("title").text).to eq("Bikes & Bots – HCB")
    expect(response.body).not_to include("&amp;amp;")
  end

  it "still HTML-escapes angle brackets in page titles" do
    event = create(:event, is_public: true, name: "<b>Unsafe</b> & Club")

    get event_path(event)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("<title>&lt;b&gt;Unsafe&lt;/b&gt; &amp; Club – HCB</title>")
  end
end
