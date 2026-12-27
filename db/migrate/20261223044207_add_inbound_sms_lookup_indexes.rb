# frozen_string_literal: true

# Twilio::ProcessWebhookJob runs for every inbound SMS and looks up the sender
# by `users.phone_number` and the texts we sent them by `twilio_messages.to`.
# Neither column is indexed, so each lookup needs a sequential scan.
class AddInboundSmsLookupIndexes < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def up
    # A concurrent build waits for older transactions to finish. The build's
    # lock doesn't block reads or writes, so it can wait longer than the
    # default lock timeout instead of failing the deploy.
    safety_assured { execute "SET lock_timeout = '2min'" }

    # A failed concurrent build leaves an invalid index behind, which
    # `if_not_exists` would otherwise skip. Drop it so it's rebuilt.
    if index_exists?(:users, :phone_number, valid: false)
      remove_index :users, :phone_number, algorithm: :concurrently
    end

    # Twilio::ProcessWebhookJob#find_user, on every inbound SMS
    add_index :users, :phone_number, algorithm: :concurrently, if_not_exists: true

    # A failed concurrent build leaves an invalid index behind, which
    # `if_not_exists` would otherwise skip. Drop it so it's rebuilt.
    if index_exists?(:twilio_messages, :to, valid: false)
      remove_index :twilio_messages, :to, algorithm: :concurrently
    end

    # Twilio::ProcessWebhookJob#sent_messages, the texts sent to the sender's number
    add_index :twilio_messages, :to, algorithm: :concurrently, if_not_exists: true
  end

  def down
    remove_index :users, :phone_number, algorithm: :concurrently, if_exists: true
    remove_index :twilio_messages, :to, algorithm: :concurrently, if_exists: true
  end

end
