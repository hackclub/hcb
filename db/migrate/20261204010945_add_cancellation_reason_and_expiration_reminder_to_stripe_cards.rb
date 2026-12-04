# frozen_string_literal: true

class AddCancellationReasonAndExpirationReminderToStripeCards < ActiveRecord::Migration[8.1]
  def change
    add_column :stripe_cards, :cancellation_reason, :string
    add_column :stripe_cards, :expiration_reminder_sent_at, :datetime
  end
end
