# frozen_string_literal: true

module McpService
  module Tools
    class GetTransaction < Base
      # How long a receipt's `url` works. Anyone with the link can download the
      # file without signing in, and tool results end up in chats and logs, so
      # it can't be Receipt#url, which never expires.
      RECEIPT_URL_EXPIRES_IN = 1.hour

      tool_name "get_transaction"
      title "Get transaction"
      description <<~DESCRIPTION.squish
        Gets one transaction by its ID (lit_...): whether it has a receipt (has_receipt, missing_receipt), the receipts
        attached to it, for a card charge the last four digits of the card it was made on (card.last4), its comments
        (oldest first), and `details` about what the transaction is, depending on its type:
        for transfers out (ACH, mailed check, wire, PayPal, Wise) the recipient's name, status and dates; for HCB transfers
        the organizations on each side, the reason, status and dates; for invoice payments the sponsor, invoice and status;
        for donations the donor's name ("Anonymous Donor" when they chose to stay anonymous), message and status; for check
        deposits the status and estimated arrival date; for reimbursements the report. Transactions of other types have no
        `details`. `details.status` is the transfer's, invoice's, donation's or
        check deposit's own state in snake_case (e.g. in_transit, due_soon), separate from the transaction's `status`. A
        transfer's `created_at` is when it was requested, not when it was sent: `approved_at` and `sent_at` are only there
        when HCB recorded them, and a mailed check's `send_date` is the day it was scheduled to be mailed.
        Each receipt's `url` downloads its file with a plain GET (following redirects), without signing in, until `url_expires_at`;
        call this again for a new one. Anyone with the link can open the receipt, so only share it with people who should see it.
      DESCRIPTION
      input_schema(
        properties: {
          transaction_id: { type: "string", description: "The transaction's ID (lit_...). txn_... IDs still work but are deprecated." }
        },
        required: ["transaction_id"]
      )
      annotations(read_only_hint: true, destructive_hint: false, idempotent_hint: true, open_world_hint: false)

      class << self
        private

        def perform(context, transaction_id:)
          item = find_transaction!(transaction_id)
          context.authorize!(item, :show?)

          transaction = Serializer.transaction(item)
          # A charge on a card grant's card is authored by the grant's recipient
          transaction[:author]&.delete(:slug) unless show_grant_recipient_slug?(context, item.primary_ledger&.card_grant)

          url_expires_at = RECEIPT_URL_EXPIRES_IN.from_now

          # As Api::V4::CommentsController#index lists them: the comment policy's
          # relation scope leaves out admin-only comments.
          comments = context.authorized_scope(item.hcb_code.all_comments).includes(:user, :file_attachment).reorder(created_at: :asc)

          result = transaction.merge(
            receipts: item.receipts.with_attached_file.map { |receipt| Serializer.receipt(receipt, url_expires_at:) },
            comments: comments.map { |comment| Serializer.comment(comment) }
          )
          details = details(context, item)
          result[:details] = details if details.present?
          result
        end

        # What the transaction's linked object is, as its page and the v4 API
        # show it to anyone who can see the transaction. Left out: emails,
        # account, routing and card numbers, addresses, and anything behind a
        # stricter rule than the transaction's own.
        def details(context, item)
          object = item.linked_object
          return if object.nil?

          case item.linked_object_type
          when "AchTransfer"
            outgoing_transfer(object, status: object.status_text, scheduled_on: object.scheduled_on)
          when "Check"
            outgoing_transfer(object, recipient_name: object.lob_address&.name, status: object.status_text, send_date: object.send_date&.to_date,
                                      expected_delivery_date: object.expected_delivery_date&.to_date, memo: object.memo)
          when "IncreaseCheck"
            outgoing_transfer(object, status: object.state_text, memo: object.memo, check_number: object.check_number)
          when "PaypalTransfer"
            outgoing_transfer(object, status: object.state_text)
          when "Wire", "WiseTransfer"
            outgoing_transfer(object, status: object.state_text, sent_at: object.try(:sent_at), recipient_country: object.recipient_country,
                                      amount_cents: object.amount_cents, currency: object.currency, return_reason: object.return_reason)
          when "Disbursement::Outgoing", "Disbursement::Incoming"
            disbursement(object)
          when "Invoice"
            {
              invoice_id: object.public_id,
              sponsor_name: object.sponsor.name,
              status: status(object.state_text),
              description: object.item_description,
              amount_cents: object.item_amount,
              due_date: object.due_date&.to_date&.iso8601,
              sent_at: object.created_at.iso8601
            }.compact
          when "Donation"
            anonymous = object.anonymous? || !!object.recurring_donation&.anonymous?
            {
              donor_name: anonymous ? "Anonymous Donor" : object.name,
              message: object.message.presence,
              recurring: object.recurring?,
              status: status(object.state_text),
              donated_at: object.donated_at.iso8601
            }.compact
          when "CheckDeposit"
            { status: status(object.state_text), estimated_arrival_date: object.estimated_arrival_date&.to_date&.iso8601 }.compact
          when "Reimbursement::ExpensePayout"
            report = object.expense.report
            { report_id: report.public_id, report_name: report.name }
          end
        end

        # Only WiseTransfer records when it was sent, so `sent_at` is left to it
        # rather than passing off when a transfer was requested or approved.
        def outgoing_transfer(transfer, status:, recipient_name: transfer.recipient_name, **extra)
          {
            recipient_name:,
            status: status(status),
            payment_for: transfer.payment_for.presence,
            created_at: transfer.created_at.iso8601,
            approved_at: transfer.approved_at&.iso8601,
            **extra.transform_values { |value| value.respond_to?(:iso8601) ? value.iso8601 : value }
          }.compact
        end

        def disbursement(transfer)
          {
            reason: transfer.name,
            status: status(transfer.state_text),
            from: { id: transfer.source_event.public_id, name: transfer.source_event.name },
            to: { id: transfer.destination_event.public_id, name: transfer.destination_event.name },
            requested_by: transfer.requested_by && Serializer.user(transfer.requested_by),
            created_at: transfer.created_at.iso8601,
            transferred_at: transfer.transferred_at&.iso8601,
            scheduled_on: transfer.scheduled_on&.iso8601
          }.compact
        end

        # A model's state label ("In Transit", "Due soon") as the v4 API gives it.
        def status(state_text)
          state_text&.parameterize(separator: "_")
        end

      end

    end
  end
end
