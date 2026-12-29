# frozen_string_literal: true

module AdminMcpService
  # Two-tier resource registry for Plan Mode:
  # - Tier 1: Curated core HCB resources with rich computed facts (Ruby balances, aasm states,
  #   direct dashboard URLs, context lenses like `review_context`, smart ID/slug/URL resolution).
  # - Tier 2: Auto-introspected fallback for any other ActiveRecord model that has an ActionPolicy
  #   and is not on the R2 credential denylist, ensuring R1 ("pick a dashboard page at random").
  module ResourceRegistry
    ResourceDef = Data.define(
      :name,
      :model_class,
      :policy_class,
      :tier,
      :description,
      :searchable_columns,
      :default_columns,
      :lenses,
      :url_builder,
      :id_resolver,
      :event_scope_sql
    )

    CURATED_SPECS = {
      "organizations"  => {
        model: "Event",
        description: "HCB organizations (internally `events`). Accepts numeric ID, org_... public_id, slug, or HCB URL.",
        searchable_columns: %w[name slug],
        default_columns: %w[id slug name created_at updated_at demo_mode is_public is_indexable hidden_at transparent fee_percentage],
        lenses: %w[summary detail review_context]
      },
      "users"          => {
        model: "User",
        description: "HCB users, organizers, auditors, and admins. Accepts ID, usr_... public_id, or email.",
        searchable_columns: %w[full_name email],
        default_columns: %w[id full_name email access_level verified locked_at birthday phone_number address created_at],
        lenses: %w[summary detail review_context]
      },
      "disbursements"  => {
        model: "Disbursement",
        description: "Transfers between HCB organizations. Supports `review_context` lens hydrating both orgs' missions, balances, recent activity, and org-pair history in 1 call.",
        searchable_columns: %w[name aasm_state transfer_type],
        default_columns: %w[id name amount aasm_state transfer_type source_event_id event_id requested_by_id fulfilled_by_id scheduled_on should_charge_fee created_at updated_at],
        lenses: %w[summary detail review_context]
      },
      "ach_transfers"  => {
        model: "AchTransfer",
        description: "Outbound ACH transfers. Bank account_number and routing_number are R7 sensitive and redacted until approved in HCB.",
        searchable_columns: %w[recipient_name bank_name payment_for aasm_state],
        default_columns: %w[id recipient_name recipient_email recipient_tel bank_name payment_for amount aasm_state account_number routing_number event_id created_at updated_at],
        lenses: %w[summary detail review_context]
      },
      "transactions"   => {
        model: "CanonicalTransaction",
        description: "Canonical ledger transactions across HCB organizations (amounts in cents; negative = money leaving).",
        searchable_columns: %w[memo custom_memo],
        default_columns: %w[id amount_cents date memo custom_memo pending transaction_type created_at updated_at],
        lenses: %w[summary detail]
      },
      "card_grants"    => {
        model: "CardGrant",
        description: "Filter has_restrictions with true or false to include inherited and grant-specific controls. Includes restriction fields (merchant_lock, category_lock, keyword_lock, one_time_use, pre_authorization_required) and R7-gated grantee email.",
        searchable_columns: %w[purpose status],
        default_columns: %w[id amount_cents purpose instructions invite_message email status event_id user_id merchant_lock category_lock keyword_lock one_time_use pre_authorization_required expiration_at created_at updated_at],
        lenses: %w[summary detail]
      },
      "stripe_cards"   => {
        model: "StripeCard",
        description: "Stripe Issuing cards held by HCB users.",
        searchable_columns: %w[name status last4],
        default_columns: %w[id name status last4 card_type event_id user_id created_at updated_at],
        lenses: %w[summary detail]
      },
      "donations"      => {
        model: "Donation",
        description: "Donations made to HCB organizations.",
        searchable_columns: %w[name email message],
        default_columns: %w[id amount_cents name email message anonymous recurring event_id created_at updated_at],
        lenses: %w[summary detail]
      },
      "invoices"       => {
        model: "Invoice",
        description: "Invoices sent by HCB organizations to sponsors.",
        searchable_columns: %w[description status],
        default_columns: %w[id amount_cents status description due_date event_id sponsor_id created_at updated_at],
        lenses: %w[summary detail]
      },
      "checks"         => {
        model: "IncreaseCheck",
        description: "Outbound checks sent via Increase.",
        searchable_columns: %w[recipient_name memo aasm_state],
        default_columns: %w[id amount_cents recipient_name recipient_email memo aasm_state address_line1 address_city address_state address_zip event_id created_at],
        lenses: %w[summary detail]
      },
      "check_deposits" => {
        model: "CheckDeposit",
        description: "Inbound check deposits.",
        searchable_columns: %w[memo aasm_state],
        default_columns: %w[id amount_cents memo aasm_state event_id created_at updated_at],
        lenses: %w[summary detail]
      },
      "reimbursements" => {
        model: "Reimbursement::Report",
        description: "Reimbursement reports submitted by users to organizations.",
        searchable_columns: %w[status],
        default_columns: %w[id status event_id user_id created_at updated_at],
        lenses: %w[summary detail]
      },
      "contracts"      => {
        model: "Contract",
        description: "Fiscal sponsorship and other HCB contracts.",
        searchable_columns: %w[type aasm_state],
        default_columns: %w[id type aasm_state event_id cosigner_email created_at updated_at],
        lenses: %w[summary detail]
      },
      "comments"       => {
        model: "Comment",
        description: "Comments on HCB records (respects admin_only visibility).",
        searchable_columns: %w[commentable_type],
        default_columns: %w[id commentable_type commentable_id user_id admin_only action content created_at updated_at],
        lenses: %w[summary detail]
      },
      "event_tags"     => {
        model: "EventTag",
        description: "Internal admin tags used to categorize organizations (e.g., Robotics Team, Hackathon, Climate).",
        searchable_columns: %w[name purpose description],
        default_columns: %w[id name purpose description created_at],
        lenses: %w[summary detail]
      },
      "tags"           => {
        model: "Tag",
        description: "Organization-level transaction tags.",
        searchable_columns: %w[label],
        default_columns: %w[id label emoji color event_id created_at],
        lenses: %w[summary detail]
      },
      "ledger_audits"  => {
        model: "LedgerAudit",
        description: "Admin ledger audits.",
        searchable_columns: %w[status],
        default_columns: %w[id event_id created_at updated_at],
        lenses: %w[summary detail]
      }
    }.freeze

    ALIASES = {
      "events"                 => "organizations",
      "orgs"                   => "organizations",
      "organization"           => "organizations",
      "event"                  => "organizations",
      "user"                   => "users",
      "disbursement"           => "disbursements",
      "transfers"              => "disbursements",
      "ach_transfer"           => "ach_transfers",
      "transaction"            => "transactions",
      "canonical_transactions" => "transactions",
      "card_grant"             => "card_grants",
      "card"                   => "stripe_cards",
      "cards"                  => "stripe_cards",
      "stripe_card"            => "stripe_cards",
      "donation"               => "donations",
      "invoice"                => "invoices",
      "check"                  => "checks",
      "check_deposit"          => "check_deposits",
      "reimbursement"          => "reimbursements",
      "contract"               => "contracts",
      "comment"                => "comments"
    }.freeze

    module_function

    def all
      curated = {}
      CURATED_SPECS.each do |name, spec|
        klass = spec[:model].safe_constantize
        next unless klass && klass < ApplicationRecord && !FieldClassifier.forbidden_model?(klass) && klass.table_exists?

        curated[name] = build_resource_def(name, klass, tier: :curated, spec:)
      end

      # Tier 2: Auto-introspect every other ApplicationRecord model with a policy
      auto_introspect_models(curated)
      curated
    end

    def find(name)
      key = normalize_name(name)
      all[key]
    end

    def find!(name)
      find(name) || raise(Errors::UnknownResource, "Unknown resource '#{name}'. Call `discover` to list available resources.")
    end

    def normalize_name(name)
      raw = name.to_s.strip.downcase
      ALIASES.fetch(raw, raw)
    end

    def resource_name_for_model(model_class)
      match = all.values.find { |r| r.model_class == model_class }
      match ? match.name : model_class.table_name
    end

    def auto_introspect_models(registry)
      # Ensure policies are loaded so ApplicationPolicy.descendants is populated
      Rails.autoloaders.main.eager_load_dir(Rails.root.join("app/policies")) if ApplicationPolicy.descendants.empty?

      registered_classes = registry.values.map(&:model_class).to_set

      ApplicationPolicy.descendants.each do |policy|
        next unless policy.name.present? && !policy.name.start_with?("Api::")

        klass = begin
          policy.record_class
        rescue NameError
          nil
        end
        next unless klass && klass < ApplicationRecord && !klass.abstract_class?
        next if registered_classes.include?(klass)
        next if FieldClassifier.forbidden_model?(klass)
        next unless klass.table_exists?

        key = klass.name.underscore.tr("/", "_").pluralize
        next if registry.key?(key)

        registry[key] = build_resource_def(key, klass, tier: :auto, spec: {
                                             description: "Auto-introspected HCB model (#{klass.name}) guarded by #{policy.name}.",
                                             searchable_columns: klass.columns.select { |c| c.type.in?(%i[string text]) }.map(&:name).reject { |n| FieldClassifier.classify(klass, n, policy_class: policy).in?(%i[forbidden sensitive]) }.first(5),
                                             default_columns: klass.column_names.reject { |n| FieldClassifier.classify(klass, n, policy_class: policy) == :forbidden },
                                             lenses: %w[summary detail]
                                           })
        registered_classes << klass
      end
    end

    def build_resource_def(name, klass, tier:, spec:)
      policy_class = FieldClassifier.policy_class_for(klass)
      ResourceDef.new(
        name:,
        model_class: klass,
        policy_class:,
        tier:,
        description: spec[:description],
        searchable_columns: Array(spec[:searchable_columns]).select do |col|
          klass.column_names.include?(col.to_s) && FieldClassifier.classify(klass, col, policy_class:).in?(%i[fact ugc])
        end,
        default_columns: Array(spec[:default_columns]),
        lenses: Array(spec[:lenses] || %w[summary detail]),
        url_builder: ->(record, base_url) { build_hcb_url(record, base_url, resource: name) },
        id_resolver: ->(identifier) { resolve_record(klass, identifier) },
        event_scope_sql: nil
      )
    end

    def resolve_record(klass, raw_identifier)
      return nil if raw_identifier.blank?

      id_str = raw_identifier.to_s.strip

      # Strip HCB URL prefix if admin pasted a URL directly
      if id_str.start_with?("http://", "https://")
        uri = URI.parse(id_str) rescue nil
        if uri&.path.present?
          segments = uri.path.split("/").reject(&:blank?)
          id_str = segments.last if segments.any?
        end
      end

      if klass == Event
        return Event.find_by(id: id_str) if id_str.match?(/\A\d+\z/)
        return Event.find_by_public_id(id_str) if id_str.start_with?("org_") && Event.respond_to?(:find_by_public_id)

        return Event.find_by(slug: id_str) || Event.find_by("LOWER(slug) = ?", id_str.downcase)
      end

      if klass == User
        return User.find_by(id: id_str) if id_str.match?(/\A\d+\z/)
        return User.find_by("LOWER(email) = ?", id_str.downcase) if id_str.include?("@")
        return User.find_by_public_id(id_str) if User.respond_to?(:find_by_public_id)
      end

      if id_str.match?(/\A\d+\z/)
        return klass.find_by(id: id_str.to_i)
      end

      if klass.respond_to?(:find_by_public_id) && id_str.include?("_")
        rec = klass.find_by_public_id(id_str) rescue nil
        return rec if rec
      end

      if klass.respond_to?(:find_by_hashid)
        rec = klass.find_by_hashid(id_str) rescue nil
        return rec if rec
      end

      nil
    end

    def build_hcb_url(record, base_url, resource: nil)
      path = case record
             when Event then "/#{record.slug}"
             when Disbursement then "/disbursements/#{record.to_param}"
             when AchTransfer then "/ach_transfers/#{record.to_param}"
             when CardGrant then "/grants/#{record.to_param}"
             when StripeCard then "/stripe_cards/#{record.to_param}"
             when Donation then "/donations/#{record.to_param}"
             when Invoice then "/invoices/#{record.to_param}"
             when AdminMcp::Request then "/admin/mcp/requests/#{record.request_uid}"
             else
               # A browser-only record view for resources without a native show route.
               resource ||= resource_name_for_model(record.class.base_class)
               Rails.application.routes.url_helpers.admin_mcp_record_path(resource:, id: record.id)
             end

      "#{base_url}#{path}"
    end

    # Builds the authorized ActiveRecord relation for a resource, applying:
    # 1. R8 ("pretend not to be an admin") via context.effective_user
    # 2. User role (admin/auditor vs regular user's org memberships & transparent orgs)
    # 3. R6 (connection.record_scopes allowlist for events/card_grants/contracts)
    def grant_restricted?(grant)
      grant.restricts_merchants? || grant.disallowed_categories.present? || grant.disallowed_merchants.present? ||
        grant.one_time_use? || grant.pre_authorization_required?
    end

    def authorized_relation(resource_def, context)
      klass = resource_def.model_class
      rel = klass.all
      user = context.effective_user

      # 1. Role & R8 visibility scoping
      unless user.auditor?
        rel = scope_for_regular_user(klass, rel, user)
      end

      # Comments: non-staff can NEVER see admin_only comments!
      if klass == Comment && !user.auditor?
        rel = rel.where(admin_only: false)
      end

      # 2. R6 record scoping (applies even to admins!)
      if context.connection.record_scoped?
        rel = apply_connection_record_scopes(klass, rel, context.connection)
      end

      rel
    end

    def scope_for_regular_user(klass, rel, user)
      member_event_ids = visible_event_ids_for_regular_user(user)

      case klass.name
      when "Event"
        rel.where(id: member_event_ids).or(rel.where(is_public: true))
      when "User"
        rel.where(id: user.id)
      when "Disbursement"
        rel.where(source_event_id: member_event_ids).or(rel.where(event_id: member_event_ids))
      when "CardGrant"
        rel.where(event_id: member_event_ids).or(rel.where(user_id: user.id))
      when "StripeCard"
        rel.where(event_id: member_event_ids).or(rel.where(user_id: user.id))
      when "CanonicalTransaction"
        rel.joins(:canonical_event_mappings).where(canonical_event_mappings: { event_id: member_event_ids }).distinct
      when "Comment"
        # Regular users only see non-admin comments on their own orgs or authored by them
        rel.where(admin_only: false, user_id: user.id)
      when "EventTag"
        # EventTags are internal admin tags
        rel.none
      else
        if klass.column_names.include?("event_id")
          rel.where(event_id: member_event_ids)
        elsif klass.column_names.include?("user_id")
          rel.where(user_id: user.id)
        else
          rel.none
        end
      end
    end

    def visible_event_ids_for_regular_user(user)
      direct_ids = OrganizerPosition.where(user_id: user.id).pluck(:event_id)
      return [] if direct_ids.empty?

      # Include sub-orgs of orgs the user is on (matching HCB's ancestor_organizer_positions)
      child_ids = Event.where(parent_id: direct_ids).pluck(:id)
      (direct_ids + child_ids).uniq
    end

    def apply_connection_record_scopes(klass, rel, connection)
      event_ids = connection.scoped_ids_for(:event_ids)
      cg_ids = connection.scoped_ids_for(:card_grant_ids)
      contract_ids = connection.scoped_ids_for(:contract_ids)

      case klass.base_class.name
      when "Event"
        event_ids.any? ? rel.where(id: event_ids) : rel.none
      when "CardGrant"
        return rel.where(id: cg_ids) if cg_ids.any?
        return rel.where(event_id: event_ids) if event_ids.any?

        rel.none
      when "Contract"
        return rel.where(id: contract_ids) if contract_ids.any?
        return rel.none if event_ids.empty?

        invites = OrganizerPositionInvite.where(event_id: event_ids).select(:id)
        applications = Event::Application.where(event_id: event_ids).select(:id)
        positions = Payroll::Position.joins(:payee).merge(Payee.where(event_id: event_ids)).select(:id)
        rel.where(contractable_type: "OrganizerPositionInvite", contractable_id: invites)
           .or(rel.where(contractable_type: "Event::Application", contractable_id: applications))
           .or(rel.where(contractable_type: "Payroll::Position", contractable_id: positions))
      when "Disbursement"
        return rel.none if event_ids.empty?

        rel.where(source_event_id: event_ids, event_id: event_ids)
      when "CanonicalTransaction"
        return rel.none if event_ids.empty?

        rel.joins(:canonical_event_mappings).where(canonical_event_mappings: { event_id: event_ids }).distinct
      else
        if event_ids.any? && klass.column_names.include?("event_id")
          rel.where(event_id: event_ids)
        else
          rel.none
        end
      end
    end
  end
end
