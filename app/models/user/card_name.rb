# frozen_string_literal: true

class User
  # Works out the name that gets printed on someone's cards. Stripe allows at
  # most 24 characters, no numbers or symbols, and never lets it be changed once
  # the cardholder exists.
  #
  # app/javascript/common/card_name.js is a line-by-line port of this module, so
  # that forms can preview the name as it's typed. Change them together:
  # spec/models/user/card_name_spec.rb runs both and fails if they ever disagree.
  # That's also why this avoids Ruby-only conveniences such as `squish` and
  # `strip`, whose idea of whitespace differs from JavaScript's.
  module CardName
    MAX_LENGTH = 24

    SPACES = /[\t-\r \u0085\u00a0\u1680\u2000-\u200a\u2028\u2029\u202f\u205f\u3000]+/
    APOSTROPHES = /[\u2018\u2019\u02bc]/ # phones like to type curly ones
    NON_LATIN_LETTER = /(?!\p{Latin})\p{L}/
    UNSUPPORTED_CHARACTER = /[^\p{Latin}.,'\- ]/

    # Left out only when a name has to be shortened.
    HONORIFICS = %w[mr mrs ms miss mx dr prof rev].freeze
    SUFFIXES = %w[jr sr ii iii iv].freeze

    PROBLEMS = {
      blank: "Add your name to see how it will appear on cards.",
      too_long: "Names on cards can be at most #{MAX_LENGTH} characters.",
      non_latin: "Names on cards can only use Latin letters.",
      characters: "Names on cards can only use letters, spaces, periods, commas, hyphens, and apostrophes.",
    }.freeze

    module_function

    def normalize(name)
      name.to_s.unicode_normalize(:nfc).gsub(APOSTROPHES, "'").gsub(SPACES, " ").gsub(/\A | \z/, "")
    end

    # The name for someone who hasn't picked one. A legal name is never used in
    # place of a preferred name, even one that's too long, since it may be a
    # deadname.
    def automatic(preferred_name:, full_name:)
      preferred_name = normalize(preferred_name)

      shorten(preferred_name.empty? ? normalize(full_name) : preferred_name)
    end

    # Why a normalized name can't be printed (a key of PROBLEMS), or nil if it can.
    def problem(name)
      return :blank if name.empty?
      return :too_long if name.length > MAX_LENGTH
      return :non_latin if name.match?(NON_LATIN_LETTER)
      return :characters if name.match?(UNSUPPORTED_CHARACTER) || !name.match?(/\p{Latin}/)

      nil
    end

    # Drops as little as possible: titles, then middle names, then all but the
    # initial of the last name.
    def shorten(name)
      return name if name.length <= MAX_LENGTH

      words = significant_words(name)
      return truncate(name, MAX_LENGTH) if words.empty?

      short = words.join(" ")
      return short if short.length <= MAX_LENGTH
      return truncate(short, MAX_LENGTH) if words.one?

      short = "#{words.first} #{words.last}"
      return short if short.length <= MAX_LENGTH

      "#{truncate(words.first, MAX_LENGTH - 2)} #{words.last[/\p{L}/]}"
    end

    # The words of a name in the order they're spoken, without titles.
    def significant_words(name)
      words = name.split(/ /)
      words = words.drop(1) while words.many? && title?(words.first, HONORIFICS)
      words = words[0...-1] while words.many? && title?(words.last, SUFFIXES)

      # "Hackworth, Fiona" is Fiona Hackworth
      parts = words.join(" ").split(/,/).map { |part| normalize(part) }.reject(&:empty?)
      parts = parts.reverse if parts.length == 2

      parts.join(" ").split(/ /).grep(/\p{L}/)
    end

    def title?(word, titles)
      titles.include?(word.gsub(/[.,]/, "").downcase)
    end

    def truncate(name, length)
      normalize(name[0, length])
    end
  end

end
