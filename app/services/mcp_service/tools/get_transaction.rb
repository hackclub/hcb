# frozen_string_literal: true

module McpService
  module Tools
    class GetTransaction < Base
      tool_name "get_transaction"
      title "Get transaction"
      description <<~DESC.squish
        Gets one transaction by its ID (lit_...): whether it has a receipt (has_receipt, missing_receipt), the receipts
        attached to it, its comments (oldest first), and `details` about what the transaction is, depending on its type:
        for transfers out (ACH, mailed check, wire, PayPal, Wise) the recipient's name, status and dates; for HCB transfers
        the organizations on each side and the reason; for invoice payments the sponsor and invoice; for donations the
        donor's name ("Anonymous Donor" when they chose to stay anonymous) and message; for card charges the card's last
        four digits. Transactions of other types have no `details`.
      DESC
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

          # As Api::V4::CommentsController#index lists them: the comment policy's
          # relation scope leaves out admin-only comments.
          comments = context.authorized_scope(item.hcb_code.all_comments).includes(:user, :file_attachment).reorder(created_at: :asc)

          result = Serializer.transaction(item).merge(
            receipts: item.receipts.with_attached_file.map { |receipt| Serializer.receipt(receipt) },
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
            outgoing_transfer(object, status: object.status_text, sent_at: object.created_at, scheduled_on: object.scheduled_on)
          when "Check"
            outgoing_transfer(object, recipient_name: object.lob_address&.name, status: object.status_text, sent_at: object.send_date,
                                      expected_delivery_date: object.expected_delivery_date&.to_date, memo: object.memo)
          when "IncreaseCheck"
            outgoing_transfer(object, status: object.state_text, sent_at: object.approved_at, memo: object.memo, check_number: object.check_number)
          when "PaypalTransfer"
            outgoing_transfer(object, status: object.state_text, sent_at: object.created_at)
          when "Wire", "WiseTransfer"
            outgoing_transfer(object, status: object.state_text, sent_at: object.created_at, recipient_country: object.recipient_country,
                                      amount_cents: object.amount_cents, currency: object.currency, return_reason: object.return_reason)
          when "Disbursement::Outgoing", "Disbursement::Incoming"
            disbursement(object)
          when "Invoice"
            {
              invoice_id: object.public_id,
              sponsor_name: object.sponsor.name,
              status: object.state_text,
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
              status: object.state_text,
              donated_at: object.donated_at.iso8601
            }.compact
          when "CheckDeposit"
            { status: object.state_text, estimated_arrival_date: object.estimated_arrival_date&.to_date&.iso8601 }.compact
          when "Reimbursement::ExpensePayout"
            report = object.expense.report
            { report_id: report.public_id, report_name: report.name }
          when "CardCharge"
            card_charge(context, object)
          end
        end

        def outgoing_transfer(transfer, status:, sent_at:, recipient_name: transfer.recipient_name, **extra)
          {
            recipient_name:,
            status:,
            payment_for: transfer.payment_for.presence,
            sent_at: sent_at&.iso8601,
            **extra.transform_values { |value| value.respond_to?(:iso8601) ? value.iso8601 : value }
          }.compact
        end

        def disbursement(transfer)
          {
            reason: transfer.name,
            status: transfer.state_text,
            from: { id: transfer.source_event.public_id, name: transfer.source_event.name },
            to: { id: transfer.destination_event.public_id, name: transfer.destination_event.name },
            requested_by: transfer.requested_by && Serializer.user(transfer.requested_by),
            transferred_at: transfer.transferred_at&.iso8601,
            scheduled_on: transfer.scheduled_on&.iso8601
          }.compact
        end

        # The card's last four digits, as the transaction's page shows them: to
        # those who can see the card's transactions, once it's been activated.
        def card_charge(context, charge)
          card = charge.stripe_card
          return if card.nil? || !card.initially_activated? || !context.allowed_to?(card, :transactions?)

          { card_id: card.public_id, card_last4: card.last4 }
        end

      end

    end
  end
end
