# frozen_string_literal: true

module WireService
  class ChargeSmallWireFee
    def initialize(event:, link:, requested_by:)
      @event = event
      @link = link
      @requested_by = requested_by
    end

    def run
      disbursement = DisbursementService::Create.new(
        name: "Low-value wire transfer fee",
        destination_event_id: EventMappingEngine::EventIds::HACK_CLUB_BANK,
        source_event_id: @event.id,
        amount: Wire::SMALL_WIRE_FEE_AMOUNT_CENTS / 100.0,
        requested_by_id: @requested_by.id,
        fronted: @event.plan.front_disbursements_enabled?,
        transfer_type: "transfer"
      ).run

      disbursement.comments.create!(content: "This #{render_money Wire::SMALL_WIRE_FEE_AMOUNT_CENTS} fee covers the cost of sending a wire under #{render_money Wire::MINIMUM_AMOUNT_CENTS}: #{@link}", user: @requested_by)

      disbursement
    end

    private

    def render_money(cents)
      ApplicationController.helpers.render_money(cents)
    end

  end
end
