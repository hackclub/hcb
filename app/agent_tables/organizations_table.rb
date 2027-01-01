# frozen_string_literal: true

class OrganizationsTable < ApplicationTable
  description <<~TEXT
    Every organization HCB holds money for. One row per organization. HCB's code and URLs
    sometimes call these events. Balances are HCB's own figures, not sums to redo.
  TEXT

  source { Event.includes(:plan, :ledger, :event_tags) }
  stale_after 10.minutes

  team_rows(:reader) { |event| event.id }

  # A balance moves when a transaction on the organization's ledger changes.
  # This finds the organization a transaction is on now. The one it was on
  # before a move is redone because the transaction's row stops pointing at
  # it (see AgentDb::Refresher), and the check below catches anything else.
  refresh_when("Ledger::Item") do |items|
    mappings = Ledger::Mapping.where(ledger_item_id: items.select(:id), on_primary_ledger: true)
    Ledger.where(id: mappings.select(:ledger_id)).where.not(event_id: nil).pluck(:event_id)
  end
  refresh_when "Event::Plan", via: :event_id

  refresh_ignores "Ledger", "Its balance is the sum of its transactions, which are followed through Ledger::Item."
  refresh_ignores "EventTag", "Staff labels are a fixed list that's rarely renamed."
  refresh_ignores "HABTM_EventTags", "Labelling an organization saves neither a record with callbacks nor a timestamp, so there's nothing to follow. Labels are up to a day old."

  reconcile "balance_cents plus uncharged_fee_cents equals the sum of the organization's transactions", <<~SQL
    SELECT o._source_id
    FROM data.organizations o
    LEFT JOIN (
      SELECT organization_id, sum(amount_cents) AS total
      FROM data.transactions
      WHERE affects_balance AND card_grant_id IS NULL
      GROUP BY organization_id
    ) t ON t.organization_id = o.id
    WHERE o.balance_cents + o.uncharged_fee_cents IS DISTINCT FROM COALESCE(t.total, 0)
  SQL

  id "The organization's ID, like org_Xk3p."
  url { |event| urls.event_url(event) }

  column :name, :text, "The organization's name.", team: :reader, user_written: true
  column :slug, :text, "The name in its HCB web address.", team: :reader
  column(:parent_organization_id, :text, "The organization this one sits under, if any. Roles on a parent carry down.", team: :reader, references: :organizations) { |event| public_id_of(Event, event.parent_id) }
  column :description, :text, "What the organization says it does.", team: :reader, user_written: true
  column :website, :text, "The organization's own website.", team: :reader, user_written: true
  column(:country, :text, "Where it operates, as an ISO 3166 two-letter code.", team: :reader) { |event| event.country }

  column(:plan, :text, "The fiscal sponsorship plan it's on.", team: :reader) { |event| event.plan&.label }
  column(:fee_percent, :numeric, "The share of incoming money HCB keeps as its fee, in percent.", team: :reader) { |event| (event.revenue_fee * 100).to_f }
  column(:status, :text, "Where it is in HCB's approval: approved, pending, rejected, awaiting_connect or unapproved.", team: :reader) { |event| event.aasm_state }
  column(:is_demo, :boolean, "A playground account that holds no real money.", team: :reader) { |event| event.demo_mode }
  column(:is_transparent, :boolean, "Anyone on the internet can see its transactions.", team: :reader) { |event| !!event.is_public }
  column(:is_frozen, :boolean, "HCB has stopped money leaving it.", team: :reader) { |event| event.financially_frozen }

  column(:balance_cents, :bigint, "What it has to spend, in cents: everything on its ledger, settled and pending, less the fees HCB hasn't charged yet. The figure HCB shows as the balance. balance_cents + uncharged_fee_cents equals the sum of its transactions where affects_balance.", team: :reader) { |event| event.ledger&.available_balance_cents }
  column(:uncharged_fee_cents, :bigint, "Fees it owes on money already received that HCB hasn't taken yet. Already taken out of balance_cents. Negative is a fee credit.", team: :reader) { |event| event.ledger&.fronted_fee_balance_cents }

  column :created_at, :timestamp, "When it was created in HCB.", team: :reader
  column :activated_at, :timestamp, "When it left demo mode and could hold money.", team: :reader
  column :hidden_at, :timestamp, "When it was archived. NULL while it's in use.", team: :reader

  # Staff only: nobody in the organization sees these on the website.
  column(:risk_level, :text, "The risk level HCB staff assigned: zero, slight, moderate or high. NULL if never assessed.") { |event| event.risk_level }
  column(:labels, :text_array, "Labels HCB staff put on it, like the kind of group it is.") { |event| event.event_tags.map(&:name).sort }
  column(:point_of_contact_user_id, :text, "The HCB staff member who looks after it.") { |event| public_id_of(User, event.point_of_contact_id) }

  sensitive :address, "Its mailing address."

end
