# frozen_string_literal: true

class TransactionCategory
  Definition = Struct.new(
    :slug,
    :label,
    :stripe_merchant_categories,
    :hq_only,
    keyword_init: true
  ) do
    def self.load_all
      path = Rails.root.join("db/data/transaction_categories.json")
      JSON.parse(File.read(path)).to_h do |slug, attributes|
        [
          slug.freeze,
          Definition.new(
            slug:,
            label: attributes.fetch("label"),
            stripe_merchant_categories: attributes.fetch("stripe_merchant_categories", []),
            hq_only: attributes.fetch("hq_only", false),
          ).freeze
        ]
      end.freeze
    end

    alias_method(:hq_only?, :hq_only)

    # Whether an organization gets to use this category. The HQ-only ones are
    # for HCB's own revenue and Stripe costs, so only its organization does.
    # Grants is for organizations that can send card grants, or when no
    # organization has been chosen yet, since that one might.
    def available_to?(event)
      return event&.id == EventMappingEngine::EventIds::HACK_CLUB_BANK if hq_only?
      return event.nil? || event.plan.card_grants_enabled? if slug == "grants"

      true
    end

    # What an organizer can pick for an organization's payment transfer or
    # reimbursement expense, by slug. Those are real spending or income, so the
    # transfer-type categories don't fit, nor ones HCB assigns itself (fees,
    # donation and invoice imports).
    def self.payment_selectable(event)
      Definition::ALL.reject do |slug, definition|
        definition.hq_only? || slug.in?(["internal-transfer", Repayment::CATEGORY_SLUG, "fiscal-sponsorship-fees", "donations"]) || !definition.available_to?(event)
      end
    end

    # What can be picked as a transaction's category. Repayment is hidden
    # until the transactions still under it are migrated (see Repayment::CATEGORY_SLUG).
    def self.selectable
      Definition::ALL.except(Repayment::CATEGORY_SLUG)
    end

    # What an organization's transactions can be filtered by.
    def self.filterable(event)
      selectable.select { |_, definition| definition.available_to?(event) }
    end
  end

  Definition::ALL = Definition.load_all

  Definition::BY_STRIPE_MERCHANT_CATEGORY =
    Definition::ALL.each_with_object({}) do |(_slug, definition), hash|
      definition.stripe_merchant_categories.each do |stripe_merchant_category|
        hash[stripe_merchant_category] = definition
      end
    end.freeze

end
