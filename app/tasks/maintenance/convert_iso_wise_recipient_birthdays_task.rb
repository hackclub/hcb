# frozen_string_literal: true

module Maintenance
  # One-time cleanup: KRW and ZAR payout methods collected the recipient's date of birth with a
  # native date field before it became a universal field, so they hold ISO dates (YYYY-MM-DD).
  # Rewrites them as MM/DD/YYYY, the format the segmented date field saves now. Once this has run,
  # `recipient_birthday_is_valid_date` can stop accepting ISO dates.
  # Run once after deploying.
  class ConvertIsoWiseRecipientBirthdaysTask < MaintenanceTasks::Task
    ISO_DATE = /\A\d{4}-\d{2}-\d{2}\z/

    def collection
      # The birthday is encrypted, so it can't be filtered on in SQL
      LegalEntity::PayoutMethod::WiseTransfer.all
    end

    def process(payout_method)
      return unless payout_method.recipient_birthday&.match?(ISO_DATE)

      payout_method.recipient_birthday = Date.iso8601(payout_method.recipient_birthday).strftime("%m/%d/%Y")
      # Skip validations so a method missing some other field still gets its birthday converted
      payout_method.save!(validate: false, touch: false)
    rescue Date::Error
      # Not a real date, so leave it for the recipient to correct
    end

  end
end
