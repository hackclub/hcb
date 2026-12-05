# frozen_string_literal: true

require "digest"
require "json"
require "net/http"

class HQTransparencySeed
  SOURCE = URI("https://hcb.hackclub.com/api/v3/organizations/hq").freeze
  SLUG = "hq-clone"
  ORGANIZERS = {
    "hq-manager@example.com" => :manager,
    "hq-member@example.com"  => :member,
    "hq-reader@example.com"  => :reader
  }.freeze

  def initialize(limit: nil, output: $stdout)
    raise ArgumentError, "HQ_TRANSACTION_LIMIT must be positive" if limit && !limit.positive?

    @limit = limit
    @output = output
  end

  def run
    Net::HTTP.start(SOURCE.host, SOURCE.port, use_ssl: true, open_timeout: 10, read_timeout: 30) do |http|
      organization, = fetch(http, SOURCE)
      seed_organization(organization)
      import_pages(http)
    end

    @output.puts "#{@event.slug}: #{@event.ledger.items.count} ledger items, #{@event.canonical_transactions.count} settled, #{@event.canonical_pending_transactions.count} pending, #{@event.users.count} organizers."
    @event
  end

  private

  def fetch(http, uri)
    request = Net::HTTP::Get.new(uri, {
                                   "Accept"                   => "application/json",
                                   "X-HCB-Transaction-Engine" => "ledger"
                                 })
    response = http.request(request)
    raise "HQ transparency API returned HTTP #{response.code} for #{uri.request_uri}" unless response.is_a?(Net::HTTPSuccess)

    [JSON.parse(response.body), response["X-Next-Page"]]
  end

  def seed_organization(organization)
    @organizers = ORGANIZERS.keys.map.with_index do |email, index|
      User.find_or_create_by!(email:) do |user|
        user.full_name = "Local HQ #{ORGANIZERS.fetch(email).to_s.humanize}"
        user.phone_number = "+1202555010#{index}"
        user.verified = true
      end
    end

    @event = Event.find_or_create_by!(slug: SLUG) do |event|
      event.assign_attributes(
        name: organization.fetch("name"),
        website: organization["website"],
        public_message: organization["public_message"],
        created_at: organization.fetch("created_at"),
        is_public: organization.fetch("transparent"),
        plan: Event::Plan::HackClubHQ.new
      )
    end

    @organizers.each do |user|
      @event.organizer_position_invites.find_or_create_by!(user:, sender: user) do |invite|
        invite.role = ORGANIZERS.fetch(user.email)
      end
    end
  end

  def import_pages(http)
    page = 1
    seen = 0

    loop do
      uri = SOURCE.dup
      uri.path = "#{SOURCE.path}/transactions"
      uri.query = URI.encode_www_form(page:, per_page: 100, expand: "tag")
      transactions, next_page = fetch(http, uri)
      transactions = transactions.first(@limit - seen) if @limit
      import_page(transactions)
      seen += transactions.size
      @output.puts "Read #{seen} HQ transactions" if (page % 25).zero?
      break if next_page.blank? || (@limit && seen >= @limit)

      next_page = Integer(next_page, 10)
      raise "Invalid HQ transparency API pagination after page #{page}" unless next_page > page

      page = next_page
    end
  end

  def import_page(transactions)
    rows = transactions.index_by { |transaction| "HCB-000-HQ-#{transaction.fetch('id')}" }

    @event.with_lock do
      rows.except!(*HcbCode.where(hcb_code: rows.keys).pluck(:hcb_code))
      next if rows.empty?

      # Public rows have no provider records. Materialize both transaction engines
      # directly rather than invoking callbacks that derive data from those records.
      items = rows.values.map { |transaction| item_attributes(transaction) }
      item_ids = Ledger::Item.insert_all!(items, returning: %w[short_code id]).rows.to_h
      settled = []
      pending = []

      codes = rows.zip(items).map do |(code, transaction), item|
        item_id = item_ids.fetch(item.fetch(:short_code))
        attributes = item.slice(:amount_cents, :memo, :created_at).merge(
          date: item.fetch(:datetime).to_date,
          hcb_code: code,
          ledger_item_id: item_id
        )
        if transaction.fetch("pending")
          pending << attributes
        else
          settled << attributes.merge(transaction_source_type: RawCsvTransaction.name)
        end
        { hcb_code: code, event_id: @event.id, ledger_item_id: item_id, short_code: item.fetch(:short_code) }
      end

      code_ids = HcbCode.insert_all!(codes, returning: %w[ledger_item_id id]).rows.to_h
      Ledger::Mapping.insert_all!(item_ids.values.map do |id|
        { ledger_id: @event.ledger.id, ledger_item_id: id, on_primary_ledger: true }
      end)
      insert_canonical(settled, CanonicalTransaction, CanonicalEventMapping, :canonical_transaction_id)
      insert_canonical(pending, CanonicalPendingTransaction, CanonicalPendingEventMapping, :canonical_pending_transaction_id)
      insert_tags(rows.values.zip(items), item_ids, code_ids)
    end
  end

  def item_attributes(transaction)
    date = Date.iso8601(transaction.fetch("date")).in_time_zone
    digest = Digest::SHA256.hexdigest(transaction.fetch("id"))
    author_id = transaction.dig("user", "id")
    pending = transaction.fetch("pending")

    {
      amount_cents: transaction.fetch("amount_cents"),
      memo: transaction["memo"].presence || "Transaction",
      short_code: "HQ#{digest.first(12).upcase}",
      status: pending ? "pending" : "settled",
      datetime: date,
      created_at: date,
      pending_at: pending ? date : nil,
      settled_at: pending ? nil : date,
      ct_count: pending ? 0 : 1,
      cpt_count: pending ? 1 : 0,
      author_id: author_id && @organizers[Digest::SHA256.hexdigest(author_id).hex % @organizers.size].id,
      receipt_required: transaction.dig("receipts", "missing") == true
    }
  end

  def insert_canonical(rows, model, mapping_model, key)
    return if rows.empty?

    ids = model.insert_all!(rows, returning: %w[id]).rows.flatten
    mapping_model.insert_all!(ids.map { |id| { key => id, event_id: @event.id } })
  end

  def insert_tags(rows, item_ids, code_ids)
    tags = {}
    joins = rows.flat_map do |transaction, item|
      item_id = item_ids.fetch(item.fetch(:short_code))
      Array(transaction["tags"]).filter_map do |source_tag|
        label = source_tag["label"].presence
        next unless label

        tag = tags[label.downcase] ||= @event.tags.where("LOWER(label) = ?", label.downcase).first ||
                                       @event.tags.create!(label:, emoji: "🏷️", color: "muted")
        { ledger_item_id: item_id, tag_id: tag.id }
      end
    end.uniq
    return if joins.empty?

    Ledger::Item::Tag.insert_all!(joins)
    HcbCodeTag.insert_all!(joins.map do |join|
      { hcb_code_id: code_ids.fetch(join.fetch(:ledger_item_id)), tag_id: join.fetch(:tag_id) }
    end)
  end

end
