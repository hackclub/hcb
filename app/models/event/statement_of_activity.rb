# frozen_string_literal: true

class Event
  class StatementOfActivity
    prepend MemoWise

    StatementCategory = Data.define(:slug, :label)

    INTRA_ORG_TRANSFER = StatementCategory.new("intra-organization-transfer", "Intra-organization transfers")
    INTER_ORG_TRANSFER = StatementCategory.new("inter-organization-transfer", "Inter-organization transfers")

    INTERNAL_TRANSFER_SLUG = "internal-transfer"
    DISBURSEMENT_HCB_CODE_REGEX = /\AHCB-(?:500|550)-(\d+)\z/
    MAX_XLSX_LINKS = 65_530 # Excel's limit per worksheet

    attr_reader(:event, :event_group, :include_descendants)

    def initialize(
      event_or_event_group,
      start_date_param: nil,
      end_date_param: nil,
      include_descendants: false
    )
      @event_group, @event = nil

      case event_or_event_group
      when Event
        @event = event_or_event_group
      when Event::Group
        @event_group = event_or_event_group
      else
        raise(ArgumentError, "unsupported event_or_event_group: #{event_or_event_group.inspect}")
      end

      @start_date_param = start_date_param
      @end_date_param = end_date_param
      @include_descendants = include_descendants
    end

    def supports_descendants?
      event.present?
    end

    memo_wise def start_date
      if start_date_param.respond_to?(:to_date)
        start_date_param.to_date
      elsif events.present?
        events.map { |event| event.activated_at || event.created_at }.min.to_date
      else
        Time.now.to_date
      end
    end

    memo_wise def end_date
      if end_date_param.respond_to?(:to_date)
        end_date_param.to_date
      else
        Time.now.to_date
      end
    end

    memo_wise def transactions_by_category
      grouped_transactions.sort_by do |category, _transactions|
        next Float::INFINITY if category.nil? # Put the "Uncategorized" category at the end

        category_totals[category.slug]
      end.to_h
    end

    memo_wise def category_totals
      totals = transactions.includes(:category).group("category.slug").sum(:amount_cents)

      # Ideally, we'd use the preprocessed transactions categories provided by `grouped_transactions`. However, in this case, it's more efficient to use the raw `transactions` so that we can compute the majority of these category totals in SQL. Then, we use `grouped_transactions` to correct/replace the category totals for Internal Transfers (which get split into Intra/Inter org transfers) and for payments between organizations in the statement (which move to Intra org transfers)
      intra_payments = grouped_transactions.fetch(INTRA_ORG_TRANSFER, []).reject { |t| t.category.slug == INTERNAL_TRANSFER_SLUG }
      return totals unless totals.key?(INTERNAL_TRANSFER_SLUG) || intra_payments.any?

      intra_payments.each { |t| totals[t.category.slug] -= t.amount_cents }
      virtual_totals = grouped_transactions
                       .slice(INTRA_ORG_TRANSFER, INTER_ORG_TRANSFER)
                       .transform_keys(&:slug)
                       .transform_values { |txns| txns.sum(&:amount_cents) }

      totals.except(INTERNAL_TRANSFER_SLUG).merge(virtual_totals)
    end

    memo_wise def net_asset_change
      transactions.sum(:amount_cents)
    end

    # Repayments pay an expense back, so they lower expenses rather than count
    # as revenue.
    memo_wise def total_revenue
      transactions.where("amount_cents > 0").sum(:amount_cents) - repayments_received - intra_org_transfer_amounts.select(&:positive?).sum
    end

    memo_wise def total_expense
      transactions.where("amount_cents < 0").sum(:amount_cents) + repayments_received - intra_org_transfer_amounts.select(&:negative?).sum
    end

    memo_wise def repayments_received
      transactions.where("amount_cents > 0").where(ledger_item_id: Repayment.received_ledger_items.select(:id)).sum(:amount_cents)
    end

    memo_wise def xlsx
      io = StringIO.new
      workbook = WriteXLSX.new(io)

      bold = workbook.add_format(bold: 1)

      worksheet = workbook.add_worksheet("Statement of Activity")
      subject_name = @event_group&.name || @event.name
      # write_string keeps user-provided values (e.g. a memo starting with "=")
      # from being interpreted as formulas or links.
      worksheet.write_string("A1", "#{subject_name}'s Statement of Activity", bold)

      worksheet.set_column("A:A", 40) # Set first column width to 40

      current_row = 2
      link_count = 0
      write_row = ->(*column_values, url: nil, level: nil, format: nil) do
        column_values.each_with_index do |value, column|
          if value.is_a?(Numeric)
            worksheet.write_number(current_row, column, value, format)
          else
            worksheet.write_string(current_row, column, value, format)
          end
        end

        if url
          link_count += 1
          # write_url raises past the limit, so any further URLs are plain text
          if link_count <= MAX_XLSX_LINKS
            worksheet.write_url(current_row, column_values.size, url)
          else
            worksheet.write_string(current_row, column_values.size, url)
          end
        end

        if level
          # Syntax: set_row(row, height, format, hidden, level, collapsed)
          worksheet.set_row(current_row, nil, nil, 0, level)
        end

        current_row += 1
      end

      if @event_group.present?
        write_row.call("Included organizations:", format: bold)
        @event_group.events.each do |event|
          write_row.call(event.name, level: 1)
        end
        write_row.call("Total organization count:", @event_group.events.count)

        current_row += 2 # Give some space before the transaction list
      end

      # Header row for transaction list
      if @event_group.present?
        write_row.call("Transaction Memo", "Amount", "Organization", "URL", format: bold)
      else
        write_row.call("Transaction Memo", "Amount", "URL", format: bold)
      end

      transactions_by_category.to_a.each do |category, transactions|
        category_name = category&.label || "Uncategorized"
        category_total = category_totals[category&.slug] / 100.0

        transactions.each do |transaction|
          memo = transaction.memo
          amount_cents = transaction.amount_cents / 100.0
          url = Rails.application.routes.url_helpers.hcb_code_url(transaction.local_hcb_code)
          if @event_group.present?
            write_row.call(memo, amount_cents, transaction.event.name, url:, level: 1)
          else
            write_row.call(memo, amount_cents, url:, level: 1)
          end
        end

        write_row.call(category_name, category_total, format: bold)
      end

      workbook.close
      io.string
    end

    memo_wise def events
      if event_group
        event_group.events.to_a
      elsif include_descendants
        [
          event,
          *Event.where(id: event.descendant_ids).to_a
        ]
      else
        [event]
      end
    end

    private

    attr_reader(:start_date_param, :end_date_param)

    # Money moved between two included organizations is neither raised nor spent by the group.
    # Only transfers with both legs in range are left out, so raised + spent still equals net.
    def intra_org_transfer_amounts
      grouped_transactions.fetch(INTRA_ORG_TRANSFER, [])
                          .group_by { |transaction| transaction.hcb_code.to_s[DISBURSEMENT_HCB_CODE_REGEX, 1] }
                          .values
                          .select { |legs| legs.sum(&:amount_cents).zero? }
                          .flatten
                          .map(&:amount_cents)
    end

    memo_wise def grouped_transactions
      transactions.includes(:category, :local_hcb_code, :event).group_by do |transaction|
        reporting_category_for(transaction)
      end
    end

    def reporting_category_for(transaction)
      category = transaction.category
      disbursement_id = transaction.hcb_code.to_s[DISBURSEMENT_HCB_CODE_REGEX, 1]&.to_i
      return category unless category && disbursement_id

      disbursement = intra_organization_disbursements[disbursement_id]
      if category.slug == INTERNAL_TRANSFER_SLUG
        disbursement ? INTRA_ORG_TRANSFER : INTER_ORG_TRANSFER
      # A payment between two organizations in the statement is neither's
      # revenue or expense. A repayment isn't in
      # intra_organization_disbursements, so it keeps its category.
      elsif disbursement&.transfer_type_payment?
        INTRA_ORG_TRANSFER
      else
        category
      end
    end

    # Transfers in the statement with both organizations in it, by id: those
    # categorized as internal transfers, and payments. A repayment is left out,
    # whatever its category, since its sides then report the repaid expense:
    # repayments_received already takes its incoming side out of revenue.
    memo_wise def intra_organization_disbursements
      event_ids = events.map(&:id)
      disbursement_transactions = transactions.where("canonical_transactions.hcb_code ~ ?", "^HCB-(500|550)-\\d+$")
      disbursement_id_sql = Arel.sql("substring(canonical_transactions.hcb_code from 'HCB-(?:500|550)-(\\d+)')::int")
      internal_transfer_ids = disbursement_transactions
                              .joins(:category_mapping)
                              .where(transaction_category_mappings: { category: TransactionCategory.where(slug: INTERNAL_TRANSFER_SLUG) })
                              .select(disbursement_id_sql)
      # A repayment transfer, or one marked as a repayment, is linked through its incoming side (see Repayment.markable_item).
      repayment_ids = Repayment.received_ledger_items.where(linked_object_type: "Disbursement::Incoming").select(:linked_object_id)

      in_scope = Disbursement.where(source_event_id: event_ids, event_id: event_ids).where.not(id: repayment_ids)
      in_scope.where(id: internal_transfer_ids)
              .or(in_scope.transfer_type_payment.where(id: disbursement_transactions.select(disbursement_id_sql)))
              .select(:id, :transfer_type)
              .index_by(&:id)
    end

    def transactions
      CanonicalTransaction
        .joins(:canonical_event_mapping)
        .where(canonical_event_mapping: { event_id: events.map(&:id), subledger_id: nil })
        .where("date between ? AND ?", start_date, end_date)
        .includes(:local_hcb_code)
        .strict_loading
    end

  end

end
