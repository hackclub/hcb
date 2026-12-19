# frozen_string_literal: true

class Ledger
  module Balance
    # Enqueued from the ledger mapping and item hooks whenever a ledger's
    # balance may have changed. Idempotent, so duplicate enqueues are harmless.
    class NotifyObserversJob < ApplicationJob
      queue_as :low

      def perform(ledger_id:)
        ledger = Ledger.find_by(id: ledger_id)
        return unless ledger

        balance_cents = ledger.available_balance_cents
        ledger.balance_observers.includes(:user).find_each do |observer|
          # Skip users who've lost access since creating the alert.
          observer.check!(balance_cents:) if Authz.for(observer.user).allowed_to?(:show?, ledger)
        end
      end

    end
  end

end
