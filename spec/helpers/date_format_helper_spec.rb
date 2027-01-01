# frozen_string_literal: true

require "rails_helper"

RSpec.describe DateFormatHelper, type: :helper do
  def parse(html)
    Nokogiri::HTML.fragment(html).at("time")
  end

  describe "#format_date" do
    it "renders a calendar date as-is, without converting it to the viewer's time zone" do
      time = parse(helper.format_date(Date.new(2026, 12, 2)))

      expect(time.text).to eq("Dec 2, 2026")
      expect(time["datetime"]).to eq("2026-12-02")
      expect(time["data-local"]).to be_nil
      expect(time["aria-label"]).to eq("Wednesday, December 2, 2026")
      expect(time["class"]).to eq("tooltipped tooltipped--n")
    end

    it "localizes a time and leaves the tooltip for local-time to fill in" do
      time = parse(helper.format_date(Time.utc(2026, 12, 2, 23, 4)))

      expect(time.text).to eq("Dec 2, 2026")
      expect(time["data-local"]).to eq("time")
      expect(time["data-format"]).to eq("%b %-d, %Y")
      expect(time["aria-label"]).to be_nil
      expect(time["class"]).to eq("tooltipped tooltipped--n")
    end

    it "takes a tooltip direction and extra classes" do
      time = parse(helper.format_date(Date.new(2026, 12, 2), tooltip: :w, class: "muted"))

      expect(time["class"]).to eq("muted tooltipped tooltipped--w")
    end

    it "can skip the tooltip" do
      time = parse(helper.format_date(Date.new(2026, 12, 2), tooltip: false))

      expect(time["class"]).to be_nil
      expect(time["aria-label"]).to be_nil
    end

    it "returns nil for nil" do
      allow(Rails.error).to receive(:unexpected)

      expect(helper.format_date(nil)).to be_nil
    end
  end

  describe "#format_datetime" do
    it "includes the time" do
      time = parse(helper.format_datetime(Time.utc(2026, 12, 2, 15, 4)))

      expect(time.text).to eq("Dec 2, 2026, 3:04 PM")
      expect(time["data-format"]).to eq("%b %-d, %Y, %-l:%M %p")
    end

    it "shows only the date for a calendar date" do
      expect(parse(helper.format_datetime(Date.new(2026, 12, 2))).text).to eq("Dec 2, 2026")
    end
  end

  describe "#format_short_date" do
    before { travel_to Time.utc(2026, 12, 15, 12) }

    it "leaves out the year for a time from this year, and still localizes it" do
      time = parse(helper.format_short_date(Time.utc(2026, 12, 2, 23, 4)))

      expect(time.text).to eq("Dec 2")
      expect(time["data-local"]).to eq("time")
      expect(time["data-format"]).to eq("%b %-d")
      expect(time["class"]).to be_nil
    end

    it "includes the year for a time from another year" do
      expect(parse(helper.format_short_date(Time.utc(2025, 12, 2, 23, 4))).text).to eq("Dec 2, 2025")
    end

    it "renders calendar dates as-is" do
      expect(parse(helper.format_short_date(Date.new(2026, 12, 2))).text).to eq("Dec 2")
      expect(parse(helper.format_short_date(Date.new(2025, 12, 2))).text).to eq("Dec 2, 2025")
    end
  end
end
