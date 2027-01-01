# frozen_string_literal: true

module PayeeService
  # Saves a new payee (recipient) for an org. With `managed`, the org will enter
  # the payout details itself, so the payee gets a legal entity the org manages.
  # Without it, HCB emails the recipient for theirs once they're paid. Callers
  # authorize the built payee first.
  class Create
    # What's wrong with the recipient, worded for the organizer.
    class Error < ArgumentError; end

    def initialize(payee:, managed: false, entity_type: nil)
      @payee = payee
      @managed = managed
      @entity_type = entity_type
    end

    def run!
      if @managed && !LegalEntity.entity_types.key?(@entity_type)
        raise Error, "Select whether the recipient is an individual or a business."
      end

      ActiveRecord::Base.transaction do
        if @managed
          @payee.legal_entity = LegalEntity.create!(
            managing_event: @payee.event,
            entity_type: @entity_type,
            name: @payee.display_name
          )
        end

        @payee.save!
      end

      @payee
    end

  end
end
