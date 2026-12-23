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

    module_function

    def resolve(text)
      id = text.match?(%r{\Ahttps?://}) ? from_link(text) : from_public_id(text)
      id || raise(Error, "hcb_id couldn't find a record for that. It takes IDs like org_abc123 and links to records or organizations.")
    end

    def from_public_id(text)
      model = MODELS[text.split("_", 2).first&.downcase]
      model&.constantize&.find_by_public_id(text)&.id
    end

    def from_link(text)
      parts = URI.parse(text).path.split("/").compact_blank
      return HcbCode.find_by_hashid(parts[1])&.ledger_item_id if parts.first == "hcb" && parts.size > 1
      return parts[1].to_i if parts.first == "admin" && parts[1]&.match?(/\A\d+\z/)

      index = parts.index { |part| PATHS.key?(part) }
      return Event.friendly.find_by_friendly_id(parts.first)&.id if parts.any? && (index.nil? || parts[index + 1].nil?)

      find(PATHS.fetch(parts[index]).constantize, parts[index + 1]) if index
    rescue URI::InvalidURIError, ActiveRecord::RecordNotFound
      nil
    end

    def find(model, key)
      return key.to_i if key.match?(/\A\d+\z/)

      (model.find_by_hashid(key) if model.respond_to?(:find_by_hashid))&.id ||
        (model.friendly.find_by_friendly_id(key).id if model.respond_to?(:friendly))
    end

  end
end
