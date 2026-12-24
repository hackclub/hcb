# frozen_string_literal: true

module McpService
  module Tools
    class ListDonations < Base
      DEFAULT_LIMIT = 25
      MAX_LIMIT = 100

      # The statuses Donation#visible_state gives a donation that isn't
      # pending (in-transit donations show as deposited).
      STATUSES = %w[deposited refunded failed].freeze

      tool_name "list_donations"
      title "List donations"
      description <<~DESCRIPTION.squish
        Lists the donations an organization has received, newest first, leaving out ones still being paid.
        Amounts are in cents. status is #{STATUSES.join(", ")}; filter on it with `status`.
        in_transit means the payment processor hasn't paid out a deposited donation yet; HCB normally counts it in the organization's balance already.
        A refunded donation may only have been refunded in part: amount_cents is always the original amount.
        donor_name is "Anonymous Donor" when the donor asked to stay anonymous, and left out when they gave no name.
        donated_at is when the donation was paid. transaction_id is the donation's transaction (lit_...), for get_transaction.
        Page through results with `offset`.
      DESCRIPTION
      input_schema(
        properties: {
          organization_id: { type: "string", description: "The organization's ID (org_...) or slug, from list_organizations." },
          status: { type: "string", enum: STATUSES, description: "Only list donations with this status. Leave out for every donation." },
          limit: { type: "integer", minimum: 1, maximum: MAX_LIMIT, description: "How many to return (default #{DEFAULT_LIMIT})." },
          offset: { type: "integer", minimum: 0, description: "How many to skip, for paging (default 0)." }
        },
        required: ["organization_id"]
      )
      annotations(read_only_hint: true, destructive_hint: false, idempotent_hint: true, open_world_hint: false)

      class << self
        private

        def perform(context, organization_id:, status: nil, limit: DEFAULT_LIMIT, offset: 0)
          event = find_organization!(organization_id)
          context.authorize!(event, :show_in_v4?)
          raise InvalidArgument, "status must be one of: #{STATUSES.join(", ")}." if status.present? && !status.in?(STATUSES)

          # As the v4 API lists them
          donations = event.donations.not_pending.includes(:recurring_donation, :ledger_item).order(created_at: :desc, id: :desc)
          donations = donations.filter_by_visible_state(status) if status.present?

          page = donations.offset(offset).limit(limit + 1).to_a
          has_more = page.size > limit

          {
            organization: Serializer.organization(event),
            donations: page.first(limit).map { |donation| serialize(donation) },
            has_more:,
            next_offset: (offset + limit if has_more)
          }.compact
        end

        # As the v4 API's donation view, less the donor's email, the
        # attribution (referrer and UTM parameters) and the payment method.
        def serialize(donation)
          {
            id: donation.public_id,
            amount_cents: donation.amount,
            amount: Serializer.money(donation.amount),
            status: donation.visible_state,
            in_transit: (true if donation.in_transit?),
            donor_name: donation.smart_memo.presence,
            message: donation.message.presence,
            recurring: donation.recurring?,
            created_at: donation.created_at.iso8601,
            donated_at: donation.donated_at.iso8601,
            transaction_id: donation.ledger_item&.public_id,
            url: Serializer.url_helpers.donation_url(donation)
          }.compact
        end

      end

    end
  end
end
