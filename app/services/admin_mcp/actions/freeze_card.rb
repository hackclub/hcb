# frozen_string_literal: true

module AdminMcp
  module Actions
    class FreezeCard < Base
      writes :cards, :update,
             about: "Freeze a card ('frozen') or unfreeze it ('active').",
             example: "UPDATE cards SET status = 'frozen' WHERE id = 123",
             required: %w[id status],
             sets: { "status" => :any }

      def authorize!(user) = authz(user).authorize!(card, to: freeze? ? :freeze? : :defrost?)

      def check!
        raise Error, "status can only be set to 'frozen' or 'active'." unless param(:status).in?(%w[frozen active])
        raise Error, "The card is already #{param(:status)}." if freeze? ? card.frozen? : card.active?
        raise Error, "The card is canceled." if card.canceled?
        raise Error, "The card hasn't been activated yet. Its cardholder does that." if !freeze? && card.inactive?
      end

      # Stripe holds the real state, so HCB can't roll it back.
      def atomic? = false

      def run!(by)
        freeze? ? card.freeze!(frozen_by: by) : card.defrost!(defrosted_by: by)
        { result: { "id" => card.id }, changes: { "status" => [freeze? ? "active" : "frozen", param(:status)] } }
      end

      def sentence = "#{freeze? ? "Freeze" : "Unfreeze"} #{card.user&.name}'s card ending #{card.last4}"
      def facts = [{ label: "Card", value: "#{card.name || "Card"} ending #{card.last4}", url: urls.stripe_card_url(card), user_written: true }, { label: "Cardholder", value: card.user&.name, user_written: true }, organization_fact("Organization", card.event)]
      def risks = [freeze? ? "Purchases on it will be declined right away" : "It can be spent on right away"]
      def organization_ids = [card.event_id]
      def related_records = [card, card.event].compact
      def card_grant_id = card.card_grant&.id
      def record = card
      def state = { "status" => card.stripe_status }

      private

      def card = @card ||= find(StripeCard, :id, "card", table: "cards")
      def freeze? = param(:status) == "frozen"

    end
  end
end
