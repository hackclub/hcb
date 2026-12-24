# frozen_string_literal: true

require "rails_helper"
require "open3"

RSpec.describe User::CardName do
  cases = JSON.parse(Rails.root.join("spec/fixtures/card_names.json").read)

  def in_ruby(names)
    names.map do |name|
      automatic = described_class.automatic(full_name: name["full_name"], preferred_name: name["preferred_name"])
      custom = described_class.normalize(name["preferred_name"])

      {
        "name"           => automatic,
        "problem"        => described_class.problem(automatic)&.to_s,
        "custom"         => custom,
        "custom_problem" => described_class.problem(custom)&.to_s,
      }
    end
  end

  def in_javascript(names)
    output, errors, status = Open3.capture3("node", Rails.root.join("spec/support/card_name.mjs").to_s, stdin_data: names.to_json)
    raise "card_name.js failed: #{errors}" unless status.success?

    JSON.parse(output)
  end

  def expect_agreement(names)
    javascript = in_javascript(names)

    expect(javascript["maxLength"]).to eq(described_class::MAX_LENGTH)
    expect(javascript["results"].length).to eq(names.length)

    disagreements = names.zip(in_ruby(names), javascript["results"]).reject { |_, ruby, js| ruby == js }
    expect(disagreements.first(5)).to be_empty
  end

  describe "the expected names" do
    cases.each do |example|
      it "handles: #{example["why"]}" do
        name = described_class.automatic(full_name: example["full_name"], preferred_name: example["preferred_name"])

        expect(name).to eq(example["name"])
        expect(described_class.problem(name)&.to_s).to eq(example["problem"])
      end
    end

    it "are the same in the browser" do
      results = in_javascript(cases)["results"]

      expect(results.map { |result| result.slice("name", "problem") }).to eq(cases.map { |example| example.slice("name", "problem") })
    end
  end

  describe "made-up names" do
    # Pieces picked to land on the rules' edges and on places Ruby and
    # JavaScript differ: whitespace, code points, case and Unicode scripts.
    pieces = [
      "Fiona", "Hackworth", "Alexandria", "Montgomery-Smith", "O'Brien", "O\u2019Brien", "Li", "de", "la", "X",
      "Wolfeschlegelsteinhausenbergerdorff", "Dr.", "dr", "DR", "Prof", "Mrs.", "Mx", "Jr", "Jr.", "SR", "III", "iv", "V",
      "Zoë", "Zoe\u0308", "ßen", "ŒUVRE", "İpek", "ıd", "ǅ", "ﬁ", "ⅷ", "ª", "ʼn", "\u0301",
      "小明", "Иван", "Οδυσσέας", "محمد", "𠮷", "𝓕", "🦕", "👩‍👧", "69", "∂", "$", "_", "\"", "\\", "&amp;", "<b>",
      ",", ".", "-", "'", ";", "/", "Smith,", ",Jr.", "\u017f", "\u212a"
    ].freeze
    separators = [
      "", "", " ", " ", " ", " ", " ", "  ", "\t", "\n", "\r\n", "\v", "\f", "\u0085", "\u00a0", "\u180e", "\u2009",
      "\u200b", "\u2028", "\u3000", "\ufeff", ", "
    ].freeze

    def made_up_name(random, pieces, separators)
      return [nil, "", " "].sample(random:) if random.rand < 0.1

      Array.new(random.rand(1..6)) { pieces.sample(random:) + separators.sample(random:) }.join
    end

    let(:names) do
      random = Random.new(RSpec.configuration.seed)

      Array.new(20_000) do
        {
          "full_name"      => made_up_name(random, pieces, separators),
          "preferred_name" => (made_up_name(random, pieces, separators) if random.rand < 0.5),
        }
      end
    end

    it "come out the same in Ruby and in the browser" do
      expect_agreement(names)
    end

    it "always fit on a card" do
      too_long = in_ruby(names).select { |result| result["name"].length > described_class::MAX_LENGTH }

      expect(too_long).to be_empty
    end

    it "never use the legal name when there's a preferred one" do
      preferred = names.reject { |name| described_class.normalize(name["preferred_name"]).empty? }
      without_legal = preferred.map { |name| name.merge("full_name" => nil) }

      expect(in_ruby(preferred)).to eq(in_ruby(without_legal))
    end
  end

  # Every character someone could type, in case Ruby's and Node's idea of a
  # letter or a space differ.
  it "treats every character in common scripts the same in Ruby and in the browser" do
    code_points = (0x20..0x2fff).to_a + (0x3000..0x30ff).to_a + (0xa640..0xabff).to_a + (0xfb00..0xffef).to_a
    names = code_points.filter_map do |code_point|
      character = [code_point].pack("U")
      next unless character.match?(/\p{Assigned}/)

      { "full_name" => "Fiona#{character}Alexandria Montgomery-Smith", "preferred_name" => "A#{character}b" }
    end

    expect_agreement(names)
  end

  it "has a message for every problem" do
    expect(described_class::PROBLEMS.keys.map(&:to_s)).to include(*cases.pluck("problem").compact.uniq, "too_long")
  end
end
