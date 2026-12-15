# frozen_string_literal: true

require "rails_helper"

RSpec.describe Metric do
  describe ".queue_for_later_from" do
    it "populates this year's metric for the subject in the background" do
      user = create(:user)
      metric = Metric::User::TotalSpent.create!(subject: user, year: Metric.year)

      expect { Metric::User::TotalSpent.queue_for_later_from(user) }
        .to have_enqueued_job(Metric::PopulateJob).on_queue("metrics").with(metric)
    end
  end

  describe "#sum_by_geocoded_location" do
    let(:metric) { Metric::User::SpendingByLocation.new }

    # Several ZIPs geocode to the same city; their spending should add up.
    it "adds together rows that geocode to the same place" do
      allow(metric).to receive(:geocode) do |location|
        { "US - VT - 05401" => "Vermont - Burlington", "US - VT - 05408" => "Vermont - Burlington", "US - CA - 94103" => "California - San Francisco" }.fetch(location)
      end

      rows = [
        { location: "US - VT - 05401", amount_spent: 1_000 },
        { location: "US - CA - 94103", amount_spent: 500 },
        { location: "US - VT - 05408", amount_spent: 250 },
      ]

      expect(metric.sum_by_geocoded_location(rows)).to eq("Vermont - Burlington" => 1_250, "California - San Francisco" => 500)
    end
  end
end
