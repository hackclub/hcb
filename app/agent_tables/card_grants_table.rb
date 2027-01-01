# frozen_string_literal: true

class CardGrantsTable < ApplicationTable
  description <<~TEXT
    Money an organization set aside for one person to spend on a virtual card, with limits on
    where it can be spent. One row per grant.
  TEXT

  source { CardGrant.includes(:event, :user, :stripe_card, :pre_authorization, :reimbursement_report, ledger: :card_grant) }
  stale_after 10.minutes

  team_rows(:reader) { |grant| grant.event_id }
  # The grantee sees their own grant, including the address it was sent to.
  own_rows(as: :member) { |grant| grant.user_id }

  # Finds the grant a transaction is on now. The grant it was on before a
  # move is redone because the transaction's row stops pointing at it (see
  # AgentDb::Refresher).
  refresh_when("Ledger::Item") do |items|
    mappings = Ledger::Mapping.where(ledger_item_id: items.select(:id), on_primary_ledger: true)
    Ledger.where(id: mappings.select(:ledger_id)).where.not(card_grant_id: nil).pluck(:card_grant_id)
  end
  # Freezing a card changes the grant's status.
  refresh_when("StripeCard") { |cards| CardGrant.where(stripe_card_id: cards.select(:id)).pluck(:id) }
  # So do a pre-authorization marked fraudulent, a report the grant was
  # converted to, and the organization turning fraud blocking on or off.
  refresh_when "CardGrant::PreAuthorization", via: :card_grant_id
  refresh_when "Reimbursement::Report", via: :card_grant_id
  refresh_when("CardGrantSetting") { |settings| CardGrant.where(event_id: settings.select(:event_id)).pluck(:id) }

  refresh_ignores "Event", "Only its ID is read."
  refresh_ignores "Ledger", "Its balance is the sum of its transactions, which are followed through Ledger::Item."
  refresh_ignores "User", "Only the recipient's name is read. Users are saved constantly for other reasons, and following them would redo grants all day for nothing. A changed name is up to a day old."

  reconcile "balance_cents equals the sum of the grant's transactions", <<~SQL
    SELECT g._source_id
    FROM data.card_grants g
    LEFT JOIN (
      SELECT card_grant_id, sum(amount_cents) AS total
      FROM data.transactions
      WHERE affects_balance AND card_grant_id IS NOT NULL
      GROUP BY card_grant_id
    ) t ON t.card_grant_id = g.id
    WHERE g.balance_cents IS DISTINCT FROM COALESCE(t.total, 0)
  SQL

  batch { |grants| { balances: McpService::Serializer.card_grant_balances(grants) } }

  id "The grant's ID, like cdg_Xk3p."
  url { |grant| urls.card_grant_url(grant) }

  column(:organization_id, :text, "The organization that gave it.", team: :reader, references: :organizations) { |grant| public_id_of(Event, grant.event_id) }
  column(:recipient_user_id, :text, "Who it was given to.", team: :reader) { |grant| public_id_of(User, grant.user_id) }
  column(:recipient_name, :text, "The recipient's name.", team: :reader, user_written: true) { |grant| grant.user&.name }
  # Readers see the grantee's name only (CardGrantPolicy#view_email?).
  column(:recipient_email, :text, "The address the grant was sent to.", team: :member, policy: [CardGrantPolicy, :email]) { |grant| grant.email }
  column(:sent_by_user_id, :text, "Who in the organization gave it.", team: :reader) { |grant| public_id_of(User, grant.sent_by_id) }

  column :amount_cents, :bigint, "What the grant was for when it was made, in cents. Top-ups and withdrawals don't change this.", team: :reader
  column(:balance_cents, :bigint, "What's left to spend, in cents.", team: :reader) { |grant, context| context[:balances][grant] }
  column(:status, :text, "As HCB shows it: Active, Invited (not accepted yet), Frozen, Expired, Returned, Converted to reimbursement or Fraudulent.", team: :reader) { |grant| grant.state_text }
  column :purpose, :text, "What the organization said it's for.", team: :reader, user_written: true
  column(:is_one_time_use, :boolean, "Closes after its first charge.", team: :reader) { |grant| !!grant.one_time_use }
  column(:needs_pre_authorization, :boolean, "The recipient must get a purchase approved before spending.", team: :reader) { |grant| grant.pre_authorization_required }

  column(:allowed_merchants, :text_array, "Merchant IDs it can be spent at. Empty means no merchant limit.", team: :reader) { |grant| list(grant.merchant_lock) }
  column(:allowed_categories, :text_array, "Merchant categories it can be spent in. Empty means no category limit.", team: :reader) { |grant| list(grant.category_lock) }
  column(:allowed_keyword, :text, "A pattern the merchant's name must match. NULL means none.", team: :reader) { |grant| grant.keyword_lock }
  column(:banned_merchants, :text_array, "Merchant IDs it can't be spent at.", team: :reader) { |grant| list(grant.banned_merchants) }
  column(:banned_categories, :text_array, "Merchant categories it can't be spent in.", team: :reader) { |grant| list(grant.banned_categories) }

  column(:expires_on, :date, "The last day it can be spent.", team: :reader) { |grant| grant.expiration_at }
  column :created_at, :timestamp, "When it was sent.", team: :reader

  def self.list(value) = Array(value).flat_map { |entry| entry.to_s.split(",") }.map(&:strip).compact_blank

end
