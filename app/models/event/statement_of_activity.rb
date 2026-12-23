# frozen_string_literal: true

class Event
  class StatementOfActivity
    prepend MemoWise

    StatementCategory = Data.define(:slug, :label)

    # The few columns of a transaction the totals need. A big statement has
    # hundreds of thousands of transactions, far too many to load as records.
    Row = Struct.new(:id, :amount_cents, :hcb_code, :category_slug)

    # One line of the statement. `category` is a TransactionCategory, a
    # StatementCategory, or nil for uncategorized transactions.
    CategorySummary = Data.define(:category, :total_cents, :transaction_count) do
      def slug = category&.slug
      def label = category&.label || "Uncategorized"
    end

    UNCATEGORIZED_PARAM = "uncategorized"
    TRANSACTIONS_PER_PAGE = 100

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

    # The statement's lines, smallest total first (so the biggest expenses lead)
    # and uncategorized transactions last.
    memo_wise def categories
      virtual_categories = [INTRA_ORG_TRANSFER, INTER_ORG_TRANSFER].index_by(&:slug)
      stored_categories = TransactionCategory.where(slug: grouped_rows.keys.compact - virtual_categories.keys).index_by(&:slug)

      grouped_rows.map do |slug, rows|
        CategorySummary.new(
          category: virtual_categories[slug] || stored_categories[slug],
          total_cents: rows.sum(&:amount_cents),
          transaction_count: rows.size
        )
      end.sort_by { |summary| summary.category.nil? ? Float::INFINITY : summary.total_cents }
    end

    # Every transaction of the statement as a record. This is slow for a big
    # statement: prefer #categories and #transactions_page.
    memo_wise def transactions_by_category
      categories.to_h do |summary|
        ids = grouped_rows.fetch(summary.slug).map(&:id)
        records = detailed_transactions(ids).includes(:category).index_by(&:id)
        [summary.category, records.values_at(*ids)]
      end
    end

    # One page of a category's transactions, newest first. `category_param` is
    # the category's slug, or UNCATEGORIZED_PARAM.
    def transactions_page(category_param, page: nil)
      slug = category_param == UNCATEGORIZED_PARAM ? nil : category_param
      ids = Kaminari.paginate_array(grouped_rows.fetch(slug, []).map(&:id)).page(page).per(TRANSACTIONS_PER_PAGE)
      records = detailed_transactions(ids.to_a).index_by(&:id)

      Kaminari.paginate_array(records.values_at(*ids), total_count: ids.total_count).page(ids.current_page).per(TRANSACTIONS_PER_PAGE)
    end

    memo_wise def category_totals
      categories.to_h { |summary| [summary.slug, summary.total_cents] }
    end

    memo_wise def net_asset_change
      rows.sum(&:amount_cents)
    end

    # Repayments pay an expense back, so they lower expenses rather than count
    # as revenue.
    memo_wise def total_revenue
      rows.sum { |row| [row.amount_cents, 0].max } - repayments_received - intra_org_transfer_amounts.select(&:positive?).sum
    end

    memo_wise def total_expense
      rows.sum { |row| [row.amount_cents, 0].min } + repayments_received - intra_org_transfer_amounts.select(&:negative?).sum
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

      # Read only the columns the sheet shows, rather than a record per transaction.
      details = transactions
                .left_joins(:local_hcb_code)
                .pluck("canonical_transactions.id", "canonical_transactions.memo", "hcb_codes.id", "canonical_event_mapping.event_id")
                .to_h { |id, *rest| [id, rest] }
      event_names = events.to_h { |event| [event.id, event.name] }

      categories.each do |summary|
        grouped_rows.fetch(summary.slug).each do |row|
          memo, hcb_code_id, event_id = details.fetch(row.id)
          amount = row.amount_cents / 100.0
          url = hcb_code_id && Rails.application.routes.url_helpers.hcb_code_url(HcbCode.encode_id(hcb_code_id))
          if @event_group.present?
            write_row.call(memo, amount, event_names[event_id], url:, level: 1)
          else
            write_row.call(memo, amount, url:, level: 1)
          end
        end

        write_row.call(summary.label, summary.total_cents / 100.0, format: bold)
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
      grouped_rows.fetch(INTRA_ORG_TRANSFER.slug, [])
                  .group_by { |row| row.hcb_code.to_s[DISBURSEMENT_HCB_CODE_REGEX, 1] }
                  .values
                  .select { |legs| legs.sum(&:amount_cents).zero? }
                  .flatten
                  .map(&:amount_cents)
    end

    # Every transaction in the statement, newest first.
    memo_wise def rows
      transactions
        .left_joins(:category)
        .order("canonical_transactions.date DESC, canonical_transactions.id DESC")
        .pluck("canonical_transactions.id", "canonical_transactions.amount_cents", "canonical_transactions.hcb_code", "transaction_categories.slug")
        .map { |values| Row.new(*values) }
    end

    # Rows by the slug of the category they're reported under (nil when uncategorized).
    memo_wise def grouped_rows
      rows.group_by { |row| reporting_category_slug_for(row) }
    end

    def reporting_category_slug_for(row)
      slug = row.category_slug
      disbursement_id = row.hcb_code.to_s[DISBURSEMENT_HCB_CODE_REGEX, 1]&.to_i
      return slug unless slug && disbursement_id

      disbursement = intra_organization_disbursements[disbursement_id]
      if slug == INTERNAL_TRANSFER_SLUG
        disbursement ? INTRA_ORG_TRANSFER.slug : INTER_ORG_TRANSFER.slug
      # A payment between two organizations in the statement is neither's
      # revenue or expense. A repayment isn't in
      # intra_organization_disbursements, so it keeps its category.
      elsif disbursement&.transfer_type_payment?
        INTRA_ORG_TRANSFER.slug
      else
        slug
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
        .strict_loading
    end

    def detailed_transactions(ids)
      CanonicalTransaction.where(id: ids).includes(:local_hcb_code, :event).strict_loading
    end

  end

end
