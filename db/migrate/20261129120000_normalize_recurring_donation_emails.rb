# frozen_string_literal: true

class NormalizeRecurringDonationEmails < ActiveRecord::Migration[8.1]
  # `normalizes :email` on RecurringDonation only applies on write, so rows
  # saved before it was added can still have mixed-case or padded emails. The
  # User <-> RecurringDonation association matches on exact email, so those
  # donors wouldn't see their donations on /my/recurring_donations.
  def up
    # Only touches rows that aren't already normalized; the table is small.
    # The regex mirrors Ruby's `String#strip` (BTRIM only strips spaces).
    safety_assured do
      execute <<~'SQL'
        UPDATE recurring_donations
        SET email = LOWER(REGEXP_REPLACE(email, '^\s+|\s+$', '', 'g'))
        WHERE email IS NOT NULL AND email <> LOWER(REGEXP_REPLACE(email, '^\s+|\s+$', '', 'g'))
      SQL
    end
  end

  def down
    # Irreversible data cleanup; the original casing isn't needed.
  end

end
