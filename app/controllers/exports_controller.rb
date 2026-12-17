# frozen_string_literal: true

class ExportsController < ApplicationController
  include SetEvent
  include FormProvenance
  before_action :set_event, only: [:transactions, :reimbursements]
  skip_before_action :signed_in_user
  skip_verify_authorized only: :collect_email

  # Requesting an export with an `email` param creates a User for it, which
  # makes this an unauthenticated account creation path like the signup forms.
  # Scoped to that param so ordinary exports, which create nothing, are
  # unaffected: the collect_email form is the only thing that renders the token.
  invisible_captcha only: [:transactions],
                    honeypot: :remember_me,
                    if: -> { params[:email].present? }
  require_rendered_form :export_email,
                        only: [:transactions],
                        if: -> { params[:email].present? }

  def transactions
    authorize! @event, to: :show?

    should_queue = @event.canonical_transactions.size > 300

    respond_to do |format|
      format.any(*%w[json csv ledger]) do
        file_extension = params[:format]

        # CSV exports **can** support date ranges
        if file_extension == "csv" && params[:start_date].present?
          set_date_range
          return if performed?
        end

        @export = case file_extension
                  when "csv"
                    Export::Event::Transactions::Csv.new(
                      requested_by: current_user,
                      event_id: @event.id,
                      start_date: @start,
                      end_date: @end,
                      public_only: !organizer_signed_in?
                    )
                  when "json"
                    Export::Event::Transactions::Json.new(
                      requested_by: current_user,
                      event_id: @event.id,
                      public_only: !organizer_signed_in?
                    )
                  when "ledger"
                    Export::Event::Transactions::Ledger.new(
                      requested_by: current_user,
                      event_id: @event.id,
                      public_only: !organizer_signed_in?
                    )
                  end

        if @export.async?
          # A signed-in user's export is always emailed to them. Only a
          # signed-out requester (which `authorize` above limits to public
          # orgs) may supply an address via `params[:email]`. Honoring the
          # param for signed-in users would let a forged cross-site GET mail a
          # private ledger to an attacker-chosen address.
          @export.requested_by ||= User.find_or_create_by(email: params[:email]) if params[:email].present?

          if @export.requested_by.nil?
            redirect_to collect_email_exports_path(file_extension:, event_slug: params[:event]) and return
          end

          @export.save!

          ExportJob.perform_later(export_id: @export.id)

          flash[:success] = signed_in? ? "This export is too big, so we'll send you an email when it's ready." : "Your export will arrive in a few moments."

          redirect_back fallback_location: @event and return
        else
          @export.save!
          stream_file(@export.content, filename: @export.filename, type: @export.mime_type)
        end
      end

      format.pdf do
        set_date_range # PDF monthly statements require a date range
        return if performed?

        all = TransactionGroupingEngine::Transaction::All.new(event_id: @event.id).run
        TransactionGroupingEngine::Transaction::AssociationPreloader.new(transactions: all, event: @event).run!

        all.reverse.reduce(0) do |running_total, transaction|
          transaction.running_balance = running_total + transaction.amount
        end
        @transactions = all.select { |t| t.date >= @start && t.date <= @end }
        @start_balance = if @transactions.length > 0
                           @transactions.last.running_balance - @transactions.last.amount
                         elsif all.size.zero?
                           0
                         else
                           # Get the running balance of the first transaction immediately before the start date
                           # or if there's no transaction before the start date, $0.
                           all.find { |t| t.date < @start }&.running_balance || 0
                         end
        @end_balance = @transactions.first&.running_balance || @start_balance

        @withdrawn = 0
        @deposited = 0
        @transactions.each do |ct|
          if ct.amount > 0
            @deposited += ct.amount
          else
            @withdrawn -= ct.amount
          end
        end

        render_pdf "#{helpers.possessive(@event.name)} #{@start.strftime("%B %Y")} Statement"
      end
    end
  end

  def reimbursements
    authorize! @event, to: :reimbursements?

    respond_to do |format|
      format.csv do
        @export = Export::Event::Reimbursements::Csv.create(
          requested_by: current_user,
          event_id: @event.id
        )
        stream_file(@export.content, filename: @export.filename, type: @export.mime_type)
      end
    end
  end

  def collect_email
    if !params[:event_slug] || !params[:file_extension]
      redirect_to root_path
    end
    @event_slug = params[:event_slug]
    @file_extension = params[:file_extension]

    record_rendered_form :export_email
  end

  private

  # Sets `@start` and `@end`, or renders a 400 when the requested range is
  # invalid. Callers must `return if performed?`.
  def set_date_range
    start_date = params[:start_date].present? ? parse_date(params[:start_date]) : Date.today.prev_month.to_datetime
    end_date = params[:end_date].present? ? parse_date(params[:end_date]) : start_date

    if start_date.nil? || end_date.nil?
      return render plain: "Invalid date.", status: :bad_request
    end

    @start = start_date.beginning_of_month
    if @start >= Date.today.beginning_of_month
      return render plain: "Cannot create a financial statement for #{@start.strftime("%B %Y")}.", status: :bad_request
    end

    @end = end_date.end_of_month
    if @end < @start
      render plain: "End date cannot be before the start date.", status: :bad_request
    end
  end

  # Returns nil for anything that isn't a date (e.g. `?start_date=foo` from a
  # crawler) instead of raising `Date::Error`.
  def parse_date(value)
    value.to_s.to_datetime
  rescue ArgumentError # Date::Error is a subclass of ArgumentError
    nil
  end

end
