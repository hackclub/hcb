# frozen_string_literal: true

require "rails_helper"

RSpec.describe ComboboxHelper, type: :helper do
  describe "#combobox_tag" do
    let_it_be(:viewer) { create(:user) }

    before do
      # Helper specs don't run through a controller, so wire up
      # `allowed_to?` the way ApplicationController does.
      user = viewer
      helper.singleton_class.define_method(:allowed_to?) do |rule, record|
        ActionPolicy.lookup(record).new(record, user:).apply(rule)
      end
    end

    it "wires the Stimulus controller, its targets and the options endpoint" do
      html = helper.combobox_tag(:event_id, "/search")

      expect(html).to include('data-controller="combobox"')
      expect(html).to include('data-combobox-url-value="/search"')
      expect(html).to include('data-combobox-target="input"')
      expect(html).to include('data-combobox-target="hidden"')
      expect(html).to include('data-combobox-target="listbox"')
      expect(html).to include('data-combobox-target="status"')
      expect(html).to include('data-combobox-target="badge"')

      doc = Nokogiri::HTML.fragment(html)
      expect(doc.at_css("input[type=text]")["aria-controls"]).to eq(doc.at_css("ul")["id"])
    end

    # The submitted value lives in the hidden field; the visible input is
    # display-only and deliberately carries no `name`.
    it "submits through the hidden field only" do
      html = Nokogiri::HTML.fragment(helper.combobox_tag(:event_id, "/search"))

      expect(html.at_css("input[type=hidden]")["name"]).to eq("event_id")
      expect(html.at_css("input[type=text]")["name"]).to be_nil
    end

    # The gem generated a random id, so nothing could collide. Deriving it from
    # the field name is what makes `form.label` point at a focusable input, so
    # the derivation and the `id:` escape hatch both need to hold.
    it "derives the input id from the field name and leaves the hidden field without one" do
      html = Nokogiri::HTML.fragment(helper.combobox_tag("sponsor[event_id]", "/search"))

      expect(html.at_css("input[type=text]")["id"]).to eq("sponsor_event_id")
      expect(html.at_css("input[type=hidden]")["id"]).to be_nil
      expect(html.at_css("ul")["id"]).to eq("sponsor_event_id_listbox")
    end

    it "lets a caller override the input id where the derived one would collide" do
      html = Nokogiri::HTML.fragment(
        helper.combobox_tag(:event_id, "/search", id: "bulk_map_event_id")
      )

      expect(html.at_css("input[type=text]")["id"]).to eq("bulk_map_event_id")
      expect(html.at_css("ul")["id"]).to eq("bulk_map_event_id_listbox")
    end

    context "with a preselected record" do
      let_it_be(:event) { create(:event, name: "Hack Club HQ") }

      it "seeds the hidden field and the label from the record" do
        html = Nokogiri::HTML.fragment(helper.combobox_tag(:event_id, "/search", selected: event))
        wrapper = html.at_css("div.combobox")

        expect(wrapper["data-combobox-selected-value"]).to eq(event.id.to_s)
        expect(wrapper["data-combobox-label-value"]).to eq("Hack Club HQ")
        expect(html.at_css("input[type=hidden]")["value"]).to eq(event.id.to_s)
      end

      it "badges the record with its ID for admins only, leaving the label plain" do
        wrapper = -> { Nokogiri::HTML.fragment(helper.combobox_tag(:event_id, "/search", selected: event)).at_css("div.combobox") }

        expect(wrapper.call["data-combobox-badge-value"]).to be_nil

        viewer.update!(access_level: :admin)
        expect(wrapper.call["data-combobox-label-value"]).to eq("Hack Club HQ")
        expect(wrapper.call["data-combobox-badge-value"]).to eq("ID: #{event.id}")
      end
    end

    # Records keyed on something other than `id` (the disbursements endpoint
    # returns `public_id`) pass a Hash instead.
    it "accepts an explicit value/label Hash, with either string or symbol keys" do
      symbol_keys = Nokogiri::HTML.fragment(
        helper.combobox_tag(:event_id, "/search", selected: { value: "evt_123", label: "Hack Club HQ", badge: "ID: 1" })
      ).at_css("div.combobox")
      string_keys = Nokogiri::HTML.fragment(
        helper.combobox_tag(:event_id, "/search", selected: { "value" => "evt_123", "label" => "Hack Club HQ", "badge" => "ID: 1" })
      ).at_css("div.combobox")

      [symbol_keys, string_keys].each do |wrapper|
        expect(wrapper["data-combobox-selected-value"]).to eq("evt_123")
        expect(wrapper["data-combobox-label-value"]).to eq("Hack Club HQ")
        expect(wrapper["data-combobox-badge-value"]).to eq("ID: 1")
      end
    end

    # The wrapper owns the width, and the listbox is sized to it, so sizing
    # classes have to land there rather than on the borderless inner input.
    it "puts caller classes on the wrapper and keeps data attributes alongside the controller" do
      html = Nokogiri::HTML.fragment(
        helper.combobox_tag(:event_id, "/search",
                            class: "!max-w-full",
                            data: { swap_organizations_target: "combobox" })
      )
      wrapper = html.at_css("div.combobox")

      expect(wrapper["class"].split).to include("combobox", "!max-w-full")
      expect(wrapper["data-swap-organizations-target"]).to eq("combobox")
      expect(wrapper["data-controller"]).to eq("combobox")
    end

    it "passes remaining options through to the visible input" do
      html = Nokogiri::HTML.fragment(
        helper.combobox_tag(:event_id, "/search", placeholder: "Select event", disabled: true)
      )
      input = html.at_css("input[type=text]")

      expect(input["placeholder"]).to eq("Select event")
      expect(input["disabled"]).to be_present
    end

    context "with fixed choices instead of a search URL" do
      let(:choices) { [{ value: "US", label: "United States" }, { value: "CA", label: "Canada" }] }

      it "embeds the choices and leaves the URL out" do
        wrapper = Nokogiri::HTML.fragment(helper.combobox_tag(:country, choices:)).at_css("div.combobox")

        expect(wrapper["data-combobox-url-value"]).to be_nil
        expect(JSON.parse(wrapper["data-combobox-choices-value"])).to eq(choices.map(&:stringify_keys))
      end

      it "looks up the label for a preselected value" do
        html = Nokogiri::HTML.fragment(helper.combobox_tag(:country, choices:, selected: "CA"))

        expect(html.at_css("div.combobox")["data-combobox-label-value"]).to eq("Canada")
        expect(html.at_css("input[type=hidden]")["value"]).to eq("CA")
      end

      it "starts empty when the preselected value isn't a choice" do
        html = Nokogiri::HTML.fragment(helper.combobox_tag(:country, choices:, selected: "ZZ"))

        expect(html.at_css("div.combobox")["data-combobox-selected-value"]).to be_nil
        expect(html.at_css("input[type=hidden]")["value"]).to be_nil
      end
    end

    it "puts hidden_data on the submitted field, alongside its target" do
      hidden = Nokogiri::HTML.fragment(
        helper.combobox_tag(:country, "/search", hidden_data: { herb_set: "change->country=$value" })
      ).at_css("input[type=hidden]")

      expect(hidden["data-herb-set"]).to eq("change->country=$value")
      expect(hidden["data-combobox-target"]).to eq("hidden")
    end

    it "needs exactly one of a search URL or choices" do
      expect { helper.combobox_tag(:country) }.to raise_error(ArgumentError)
      expect { helper.combobox_tag(:country, "/search", choices: []) }.to raise_error(ArgumentError)
    end
  end

  describe "#country_combobox_choices" do
    it "keeps the given order and matches three-letter ISO codes and nicknames" do
      choices = helper.country_combobox_choices([%w[US United\ States], %w[GB United\ Kingdom]])

      expect(choices.pluck(:value)).to eq(%w[US GB])
      expect(choices.first[:label]).to eq("United States")
      expect(choices.second[:keywords]).to include("GBR", "UK")
      expect(choices.second[:keywords]).not_to include("GB")
    end

    it "defaults to every country, United States and Canada first" do
      expect(helper.country_combobox_choices.first(2).pluck(:value)).to eq(%w[US CA])
      expect(helper.country_combobox_choices.size).to be > 200
    end
  end
end
