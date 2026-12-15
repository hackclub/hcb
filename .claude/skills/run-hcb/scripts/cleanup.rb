# frozen_string_literal: true

# Deletes throwaway browser-test users and everything seeded under their email.
#
#   bin/rails runner .claude/skills/run-hcb/scripts/cleanup.rb [EMAIL ...]
#
# Defaults to browser-test@example.com. Refuses anything that isn't a
# browser-test*@example.com address, so it can't delete a real user.

abort "cleanup.rb only runs in development (got #{Rails.env})." unless Rails.env.development?

THROWAWAY_EMAIL = /\Abrowser-test[^@]*@example\.com\z/

emails = (ARGV.presence || ["browser-test@example.com"]).map { |email| email.strip.downcase }
unsafe = emails.grep_v(THROWAWAY_EMAIL)
abort "Refusing to clean up non-throwaway emails: #{unsafe.join(", ")}" if unsafe.any?

RecurringDonation.where(email: emails).find_each do |recurring_donation|
  recurring_donation.donations.delete_all
  recurring_donation.delete
end
Donation.where(email: emails).delete_all

User.where(email: emails).find_each do |user|
  User::Session.where(user:).delete_all
  begin
    user.destroy!
  rescue => e
    warn "Couldn't destroy #{user.email} (#{e.class}: #{e.message}); deleting the row instead."
    user.delete
  end
end

puts "Cleaned up #{emails.join(", ")}"
