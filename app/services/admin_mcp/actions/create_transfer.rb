# frozen_string_literal: true

module AdminMcp
  module Actions
    class CreateTransfer < Base
      writes :transfers, :insert,
             about: "Move money between two organizations inside HCB. If whoever approves it is an admin within their transfer limit, it's approved too. Otherwise it waits in the transfer queue.",
             example: "INSERT INTO transfers (from_organization_id, to_organization_id, amount_cents, memo) VALUES (12, 34, 50000, 'Prize money')",
             required: %w[from_organization_id to_organization_id amount_cents memo]

      def authorize!(user)
        # New organizations from an earlier step don't exist yet. Checked when this runs.
        [source, destination].compact.each do |organization|
          transfer = Disbursement.new(source_event: source || organization, destination_event: destination || organization)
          authz(user).authorize!(transfer, to: :create?)
        end
      end

      def check!
        integer(:amount_cents, positive: true)
        text(:memo, required: true)
        raise Error, "The two organizations are the same." if source && source == destination
        raise Error, "#{source.name} is frozen, so it can't send money." if source&.financially_frozen?
        raise Error, "#{destination.name} is frozen, so it can't receive money." if destination&.financially_frozen?
        raise Error, "#{source.name} only has #{money(source.balance_available_v2_cents)}." if source && source.balance_available_v2_cents < amount
        return unless source && destination

        # HCB's own rules, so the agent hears about them now and not after someone's approved it.
        transfer = Disbursement.new(source_event: source, destination_event: destination, amount:, name: text(:memo), requested_by: connection.user, transfer_type: "transfer")
        raise Error, "#{transfer.errors.full_messages.to_sentence}." if transfer.invalid?
      end

      def run!(by)
        # skip_auto_approve: HCB would otherwise approve it because the requester
        # is an admin. The approval that counts is the approver's, just below.
        service = DisbursementService::Create.new(
          source_event_id: source.id, destination_event_id: destination.id, name: text(:memo),
          amount: Money.from_cents(amount), requested_by_id: connection.user_id, transfer_type: "transfer", skip_auto_approve: true
        )
        disbursement = service.run
        # HCB only moves balances once a transaction is committed. Between BEGIN
        # and COMMIT, the next step would then see money that's already spent.
        update_balances!(service.canonical_pending_transactions) if action.atomic_group
        approved = approves_too?(by, disbursement)
        disbursement.approve_by_admin(by) if approved

        { result: { "id" => disbursement.id, "state" => disbursement.reload.aasm_state, "url" => urls.disbursement_url(disbursement) }, changes: { "transfer" => [nil, disbursement.id] } }
      end

      def sentence = "Transfer #{money(amount)} from #{source&.name || "a new organization"} to #{destination&.name || "a new organization"}"

      def facts
        [
          { label: "Amount", value: money(amount), from_agent: true },
          organization_fact("From", source, :from_organization_id),
          ({ label: "It has", value: money(source.balance_available_v2_cents), detail: "#{money(source.balance_available_v2_cents - amount)} after this" } if source),
          organization_fact("To", destination, :to_organization_id),
          { label: "Between them before", value: history },
          { label: "Memo", value: text(:memo), user_written: true },
        ].compact
      end

      def risks
        [
          ("Large: over #{money(LARGE_CENTS)}" if amount > LARGE_CENTS),
          ("These organizations have never transferred money to each other" if source && destination && earlier.none?),
          ("#{connection.user.name} has never made a transfer before" if Disbursement.where(requested_by: connection.user).none?),
          ("It uses more than half of what #{source.name} has" if source && amount * 2 > source.balance_available_v2_cents),
          ("The same amount went between them in the last week. Is this a duplicate?" if source && destination && earlier.where(amount:, created_at: 1.week.ago..).any?),
        ].compact
      end

      def money_cents = amount
      def high_stakes? = risky_money?
      def organization_ids = [source&.id, destination&.id]
      def related_records = [source, destination].compact
      def record = Disbursement.find_by(id: action.result["id"])
      def state = { "sender is frozen" => source&.financially_frozen?, "receiver is frozen" => destination&.financially_frozen? }.compact

      private

      def source = @source ||= find(Event, :from_organization_id, "organization", table: "organizations")
      def destination = @destination ||= find(Event, :to_organization_id, "organization")
      def amount = integer(:amount_cents)
      def earlier = Disbursement.where(source_event: source, destination_event: destination).where.not(aasm_state: %w[rejected errored])

      def history
        return "Nothing, one of them is new" unless source && destination

        count = earlier.count
        count.zero? ? "Nothing" : "#{count} #{"transfer".pluralize(count)} this way, #{money(earlier.sum(:amount))} in all"
      end

      # As RepaymentService::Split does, for the same reason. Money out first.
      def update_balances!(pending_transactions)
        pending_transactions.sort_by(&:amount_cents).each do |pending|
          Ledger::Item.no_touching { pending.assign_ledger_item!(map_on_create: false) }
          pending.ledger_item.assign_linked_object!
          pending.ledger_item.map!
        end
      end

      def approves_too?(by, disbursement)
        by.admin? && !connection.pretend_is_not_admin? &&
          GovernanceService::Admin::Transfer::Approval.new(transfer: disbursement, amount_cents: amount, user: by).may_approve?
      end

    end
  end
end
