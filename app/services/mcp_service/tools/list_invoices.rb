# frozen_string_literal: true

module McpService
  module Tools
    class ListInvoices < Base
      DEFAULT_LIMIT = 25
      MAX_LIMIT = 100

      # The status returned for each label Invoice#state_text gives.
      STATUSES = {
        "Deposited" => "paid", # through Stripe
        "Paid"      => "paid", # marked as paid by hand
        "Sent"      => "unpaid",
        "Due soon"  => "unpaid",
        "Overdue"   => "overdue",
        "Voided"    => "voided",
        "Refunded"  => "refunded",
        "Archived"  => "archived",
      }.freeze

      # Each filter picks out the invoices given the matching STATUSES, so an
      # invoice's status always finds it. "unpaid" finds the overdue ones too.
      STATUS_FILTERS = {
        "paid"     => ->(invoices) { invoices.where(aasm_state: "paid_v2").or(invoices.where.not(manually_marked_as_paid_at: nil)) },
        "unpaid"   => ->(invoices) { unpaid(invoices).where(archived_at: nil) },
        "overdue"  => ->(invoices) { unpaid(invoices).where(archived_at: nil).past_due },
        "voided"   => ->(invoices) { invoices.where(aasm_state: "void_v2", manually_marked_as_paid_at: nil) },
        "refunded" => ->(invoices) { invoices.where(aasm_state: "refunded_v2", manually_marked_as_paid_at: nil) },
        "archived" => ->(invoices) { unpaid(invoices).where.not(archived_at: nil) },
      }.freeze

      tool_name "list_invoices"
      title "List invoices"
      description <<~DESCRIPTION.squish
        Lists the invoices an organization has sent to sponsors, newest first.
        Amounts are in cents: amount_cents is what the invoice is for, and outstanding_cents is the same amount
        while the invoice is unpaid or overdue, and 0 once it's paid, voided, refunded or archived.
        status is paid, unpaid (not due yet), overdue, voided, refunded or archived (set aside without being paid);
        filter on it with `status`, where unpaid includes overdue invoices too.
        A refunded invoice may only have been refunded in part: amount_cents is always the original amount.
        status_label is what HCB shows: Deposited (paid through Stripe) or Paid (marked as paid by hand) for paid,
        Sent or Due soon for unpaid, and otherwise the same as status.
        transaction_id is the invoice's transaction (lit_...), for get_transaction.
        Page through results with `offset`.
      DESCRIPTION
      input_schema(
        properties: {
          organization_id: { type: "string", description: "The organization's ID (org_...) or slug, from list_organizations." },
          status: { type: "string", enum: STATUS_FILTERS.keys, description: "Only list invoices with this status (see the tool description). Leave out for every invoice." },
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
          filter = STATUS_FILTERS[status] if status.present?
          raise InvalidArgument, "status must be one of: #{STATUS_FILTERS.keys.join(", ")}." if status.present? && filter.nil?

          # The v4 API asks InvoicePolicy#index? about the org's invoices,
          # which only reads the org off them, and fails on an org with none.
          # So ask it about one blank invoice of the org's instead: the same
          # answer, whether or not the org has sent any.
          context.authorize!([Invoice.new(sponsor: Sponsor.new(event:))], :index?, with: InvoicePolicy)

          invoices = event.invoices.includes(:sponsor, :ledger_item).order(created_at: :desc, id: :desc)
          invoices = filter.call(invoices) if filter

          page = invoices.offset(offset).limit(limit + 1).to_a
          has_more = page.size > limit

          {
            organization: Serializer.organization(event),
            invoices: page.first(limit).map { |invoice| serialize(invoice) },
            has_more:,
            next_offset: (offset + limit if has_more)
          }.compact
        end

        # As Invoice#state_text has it: not paid, voided or refunded.
        def unpaid(invoices)
          invoices.where.not(aasm_state: %w[paid_v2 void_v2 refunded_v2]).where(manually_marked_as_paid_at: nil)
        end

        # As the v4 API's invoice view, less the sponsor's details: their
        # email and address are only on the invoice's own page.
        def serialize(invoice)
          status_label = invoice.state_text
          status = STATUSES.fetch(status_label)

          {
            id: invoice.public_id,
            status:,
            status_label:,
            sponsor_name: invoice.sponsor.name,
            description: invoice.item_description,
            amount_cents: invoice.item_amount,
            # Not amount_due or amount_paid: they're Stripe's, where amount_due
            # stays the total once paid, and an invoice marked as paid by hand
            # is voided with nothing paid.
            outstanding_cents: status.in?(%w[unpaid overdue]) ? invoice.item_amount : 0,
            memo: invoice.memo,
            created_at: invoice.created_at.iso8601,
            due_date: invoice.due_date&.to_date&.iso8601,
            paid_at: paid_at(invoice)&.iso8601,
            voided_at: invoice.void_v2_at&.iso8601,
            archived_at: invoice.archived_at&.iso8601,
            transaction_id: invoice.ledger_item&.public_id,
            url: Serializer.url_helpers.invoice_url(invoice)
          }.compact
        end

        # Invoice#paid_at asks Stripe, so use when HCB recorded the payment:
        # when it was marked as paid by hand, or when OpenToPaid saw Stripe's.
        def paid_at(invoice)
          return invoice.manually_marked_as_paid_at if invoice.manually_marked_as_paid?

          invoice.payout_creation_queued_at if invoice.paid_v2?
        end

      end

    end
  end
end
