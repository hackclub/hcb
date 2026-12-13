# frozen_string_literal: true

module Governance
  module Admin
    module Transfer
      class Limit
        # A temporary raise of an admin's transfer limit: an amount, and when it
        # expires. Boosts are kept as a string on the limit (`Limit#boosts`) and
        # snapshotted onto each approval attempt (`current_limit_boosts`), as
        # "amount_cents@expires_at" entries joined by commas, e.g.
        # "500000000@2026-12-15T18:00:00Z".
        #
        # A boost only covers what the usual limit can't, and the first approval
        # that needs it uses it up, even if it only needs part of it (see
        # ApprovalAttempt::Decision). Using or revoking a boost expires it, so
        # expired entries stay in the string as a record.
        Boost = Data.define(:amount_cents, :expires_at) do
          def initialize(amount_cents:, expires_at:)
            # Rounded to the second, as it's stored
            super(amount_cents: Integer(amount_cents), expires_at: expires_at.in_time_zone.change(usec: 0))
          end

          def self.parse(entry)
            amount_cents, expires_at = entry.split("@", 2)

            new(amount_cents:, expires_at: Time.zone.iso8601(expires_at))
          end

          def amount = Money.from_cents(amount_cents)

          def active?(at = Time.current) = expires_at > at

          def to_s = "#{amount_cents}@#{expires_at.utc.iso8601}"

          # How PaperTrail writes boosts into the limit's versions
          def as_json(*) = to_s
        end

        class Boost
          MINIMUM_DURATION_IN_HOURS = (Limit::WINDOW_DURATION / 1.hour).to_i
          DEFAULT_DURATION_IN_HOURS = 36
          MAXIMUM_DURATION_IN_HOURS = 7 * 24
          DURATION_IN_HOURS = MINIMUM_DURATION_IN_HOURS..MAXIMUM_DURATION_IN_HOURS

          # Stores a list of boosts in a string column
          module ListCoder
            def self.load(string)
              string.to_s.split(",").map { |entry| Boost.parse(entry) }
            end

            def self.dump(boosts)
              Array(boosts).map(&:to_s).join(",").presence
            end
          end

        end

      end
    end
  end
end
