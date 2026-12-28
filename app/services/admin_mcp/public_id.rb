# frozen_string_literal: true

module AdminMcp
  # Turns what people paste (a link, or an ID like lit_abc) into a numeric id.
  # It only decodes. Whether the row can be seen is still up to the tables.
  module PublicId
    MODELS = {
      "org" => "Event", "usr" => "User", "lit" => "Ledger::Item", "xfr" => "Disbursement", "ach" => "AchTransfer",
      "ick" => "IncreaseCheck", "wir" => "Wire", "wse" => "WiseTransfer", "don" => "Donation", "inv" => "Invoice",
      "crd" => "StripeCard", "cdg" => "CardGrant", "rmr" => "Reimbursement::Report", "rct" => "Receipt",
      "cmt" => "Comment", "tag" => "Tag", "apl" => "Event::Application", "cdp" => "CheckDeposit",
      "ivt" => "OrganizerPositionInvite", "spr" => "Sponsor", "pye" => "Payee", "len" => "LegalEntity"
    }.freeze

    PATHS = {
      "transactions" => "Ledger::Item", "users" => "User", "disbursements" => "Disbursement", "grants" => "CardGrant",
      "stripe_cards" => "StripeCard", "applications" => "Event::Application", "wires" => "Wire", "donations" => "Donation",
      "invoices" => "Invoice", "reports" => "Reimbursement::Report"
    }.freeze

    # The tables each kind of record shows up in, for asking whether an agent can see one.
    TABLES = {
      "Event" => %w[organizations public_organizations], "User" => %w[users], "Ledger::Item" => %w[transactions public_transactions],
      "Disbursement" => %w[transfers], "AchTransfer" => %w[ach_transfers], "IncreaseCheck" => %w[checks], "Wire" => %w[wires],
      "WiseTransfer" => %w[wise_transfers], "Donation" => %w[donations], "Invoice" => %w[invoices], "StripeCard" => %w[cards],
      "CardGrant" => %w[card_grants], "Reimbursement::Report" => %w[reimbursement_reports], "Receipt" => %w[receipts],
      "Comment" => %w[comments], "Tag" => %w[tags], "Event::Application" => %w[applications], "CheckDeposit" => %w[check_deposits],
      "OrganizerPositionInvite" => %w[organization_invites], "Sponsor" => %w[contacts], "Payee" => %w[payees], "LegalEntity" => %w[legal_entities]
    }.freeze

    module_function

    # When HCB had to look the record up, the block is asked whether to admit
    # it exists. Finding one and not finding one must look the same to an agent
    # that can't see it.
    def resolve(text)
      model, id = text.match?(/\Ahttps?:\/\//) ? from_link(text) : from_public_id(text)
      id = nil if id && model && block_given? && !yield(model, id)
      id || raise(Error, "hcb_id couldn't find a record for that. It takes IDs like org_abc123 and links to records or organizations you can see.")
    end

    def from_public_id(text)
      model = MODELS[text.split("_", 2).first&.downcase]
      [model, model&.constantize&.find_by_public_id(text)&.id]
    end

    def from_link(text)
      parts = URI.parse(text).path.split("/").compact_blank
      return ["Ledger::Item", HcbCode.find_by_hashid(parts[1])&.ledger_item_id] if parts.first == "hcb" && parts.size > 1
      # A number in the link is used as it is. Nothing is looked up, so nothing is given away.
      return [nil, parts[1].to_i] if parts.first == "admin" && parts[1]&.match?(/\A\d+\z/)

      index = parts.index { |part| PATHS.key?(part) }
      return ["Event", Event.friendly.find_by_friendly_id(parts.first)&.id] if parts.any? && (index.nil? || parts[index + 1].nil?)
      return unless index

      model, key = PATHS.fetch(parts[index]), parts[index + 1]
      key.match?(/\A\d+\z/) ? [nil, key.to_i] : [model, find(model.constantize, key)]
    rescue URI::InvalidURIError, ActiveRecord::RecordNotFound
      nil
    end

    def find(model, key)
      (model.find_by_hashid(key) if model.respond_to?(:find_by_hashid))&.id ||
        (model.friendly.find_by_friendly_id(key).id if model.respond_to?(:friendly))
    end

  end
end
