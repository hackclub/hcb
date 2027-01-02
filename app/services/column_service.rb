# frozen_string_literal: true

class ColumnService
  ENVIRONMENT = Rails.env.production? ? :production : :sandbox

  module Accounts
    FS_MAIN = Credentials.fetch(:COLUMN, ENVIRONMENT, :fs_main_account_id)
    FS_OPERATING = Credentials.fetch(:COLUMN, ENVIRONMENT, :fs_operating_account_id)

    def self.id_of(account_sym)
      const_get(account_sym.upcase)
    rescue
      raise ArgumentError, "unknown Column account: #{account_sym.inspect}"
    end
  end

  module AchCodes
    INSUFFICIENT_BALANCE = "R01"
    STOP_PAYMENT = "R08"
  end

  def self.conn
    @conn ||= Faraday.new url: "https://api.column.com" do |f|
      f.request :basic_auth, "", Credentials.fetch(:COLUMN, ColumnService::ENVIRONMENT, :API_KEY)
      f.request :url_encoded
      f.response :raise_error
      f.response :json
    end
  end

  # Paths are built by interpolating ids, so only allow plain segments. This
  # stops a caller-supplied value from traversing (`../`) to another endpoint
  # or smuggling in a query string. Query params belong in `params`.
  PATH_FORMAT = /\A(\/[A-Za-z0-9_-]+)+\z/

  def self.validate_path!(url)
    raise ArgumentError, "invalid Column path: #{url.inspect}" unless url.is_a?(String) && url.match?(PATH_FORMAT)
  end

  def self.get(url, params = {})
    validate_path!(url)
    conn.get(url, params).body
  end

  # Bank account details are kept out of error reporting.
  SENSITIVE_PARAMS_FILTER = ActiveSupport::ParameterFilter.new([/\Aaccount_number\z/, /\Arouting_number\z/])

  def self.post(url, params = {})
    validate_path!(url)
    raise ArgumentError, "missing idempotency_key: #{url}" if params[:idempotency_key].nil?

    idempotency_key = params.delete(:idempotency_key)
    conn.post(url, params, { "Idempotency-Key" => idempotency_key }.compact_blank).body
  rescue Faraday::Error => e
    # AppSignal turns the Rails error reporter's `context:` into tags, which
    # can't hold nested hashes, so `params`/`response_body` get dropped. Attach
    # them as custom data (which supports nesting) on the active transaction the
    # re-raised error is reported against, and keep scalars as filterable tags.
    Appsignal.add_tags(
      column_url: url,
      idempotency_key:,
      response_status: e.response_status
    )
    Appsignal.add_custom_data(
      column: {
        url:,
        params: SENSITIVE_PARAMS_FILTER.filter(params),
        idempotency_key:,
        response_status: e.response_status,
        response_body: filter_for_report(e.response_body)
      }
    )
    raise
  end

  # Hashes and arrays are filtered. Any other body (e.g. a plain-text error
  # page) is dropped, since it can't be filtered.
  def self.filter_for_report(body)
    case body
    when Hash, Array
      SENSITIVE_PARAMS_FILTER.filter(body:)[:body]
    when nil
      nil
    else
      "[OMITTED]"
    end
  end

  def self.transactions(from_date: 1.week.ago, to_date: Date.today, bank_account: Accounts::FS_MAIN)
    from_date = from_date.to_date
    to_date = to_date.to_date

    if (to_date - from_date).to_i > 100
      raise ArgumentError, "cannot fetch transactions for a range of more than 100 days"
    end

    # 1: fetch daily reports from Column
    reports = get(
      "/reporting",
      type: "bank_account_transaction",
      # We don't need to paginate here as there is one report per day and we
      # check that our date range does not exceed 100 days.
      limit: 100,
      from_date: from_date.iso8601,
      to_date: to_date.iso8601,
    )["reports"].select { |r| r["from_date"] == r["to_date"] && r["row_count"]&.>(0) }

    reports.to_h do |report|
      url = get("/documents/#{report["json_document_id"]}")["url"]
      transactions = JSON.parse(Faraday.get(url).body).select { |t| t["bank_account_id"] == bank_account && t["available_amount"].present? && t["available_amount"] != 0 }

      [report["id"], transactions]
    end
  end

  def self.schedule_bank_account_summary_report(from_date: 1.month.ago, to_date: Date.today)
    post(
      "/reporting",
      type: "bank_account_summary",
      from_date: from_date.to_date.iso8601,
      to_date: to_date.to_date.iso8601,
      idempotency_key: "#{from_date}_to_#{to_date}"
    )
  end

  def self.bank_account_summary_report(from_date: 1.month.ago, to_date: Date.today)
    reports = ColumnService.get(
      "/reporting",
      type: "bank_account_summary",
      limit: 100,
      from_date: from_date.to_date.iso8601,
      to_date: to_date.to_date.iso8601,
    )["reports"].select { |r| r["from_date"] == from_date.to_date.iso8601 && r["to_date"] == to_date.to_date.iso8601 && r["row_count"]&.>(0) }

    return reports.first
  end

  def self.bank_account_summary_report_url(from_date: 1.month.ago, to_date: Date.today)
    if report = bank_account_summary_report(from_date:, to_date:)
      return get("/documents/#{report["csv_document_id"]}")["url"]
    else
      schedule_bank_account_summary_report(from_date:, to_date:)
      return nil
    end
  end

  def self.balance_over_time(from_date: 1.month.ago, to_date: Date.today, bank_account: Accounts::FS_MAIN)
    if report = bank_account_summary_report(from_date:, to_date:)
      url = get("/documents/#{report["json_document_id"]}")["url"]
      account = JSON.parse(Faraday.get(url).body).find { |t| t["bank_account_id"] == bank_account }
      return { starting: account["available_balance_open"], closing: account["available_balance_close"] }
    else
      return { starting: nil, closing: nil }
    end
  end

  def self.ach_transfer(id)
    get("/transfers/ach/#{id}")
  end

  def self.international_wire(id)
    get("/transfers/international-wire/#{id}")
  end

  def self.return_ach(id, with:)
    post("/transfers/ach/#{id}/return", return_code: with, idempotency_key: "#{id}_return")
  end

  # This should only be shown to admins since it may contain sensitive information.
  # https://column.com/docs/workingwithapi/errors
  def self.error_to_admin_message(faraday_error)
    # A timeout or dropped connection has no response, and Column may have acted on the request anyway.
    return "Column didn't respond. If you were sending money, check whether it went through before trying again." if faraday_error.response_body.nil?

    message = faraday_error.response_body["message"]
    details = faraday_error.response_body["details"]&.map { |k, v| "#{k}: #{v}" }&.to_sentence
    [message, details].compact.join(" ")
  end

end
