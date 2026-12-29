# frozen_string_literal: true

module AdminMcpService
  module Tools
    class Discover < Base
      tool_name "discover"
      description <<~DESC.squish
        Progressively discover HCB resources, detailed field schemas (tagged as fact, untrusted_content, or sensitive),
        associations, available actions (with this connection's effective allow/require_approval/block policy),
        and saved Blazer query definitions. Call with no arguments for a compact overview, or pass `resource`
        (e.g. "disbursements", "organizations") to inspect its full schema, lenses, and relations.
      DESC

      input_schema(
        properties: {
          section: {
            type: "string",
            enum: %w[overview resources actions blazer_queries whoami],
            description: "Which slice to discover. Defaults to 'overview' (or 'resources' if `resource` is given)."
          },
          resource: {
            type: "string",
            description: "Inspect one specific resource's columns, field classifications, lenses, and associations."
          },
          offset: { type: "integer", minimum: 0, description: "Start at this saved query." },
          query: {
            type: "string",
            description: "Optional substring filter across resource names, action names, or saved Blazer query names."
          },
          intent: {
            type: "string",
            description: "Optional brief description of what you are trying to accomplish (for L3 usage telemetry)."
          }
        }
      )

      class << self
        private

        def perform(context, section: nil, resource: nil, query: nil, intent: nil, offset: 0)
          if resource.present?
            return inspect_resource(context, resource)
          end

          chosen = (section.presence || "overview").to_s
          case chosen
          when "whoami"
            whoami_payload(context)
          when "resources"
            {
              whoami: whoami_payload(context),
              resources: list_resources(query:)
            }
          when "actions"
            {
              whoami: whoami_payload(context),
              actions: list_actions(context, query:)
            }
          when "blazer_queries"
            list_blazer_queries(context, query:, offset:)
          else
            all_res = list_resources(query:)
            {
              whoami: whoami_payload(context),
              curated_resources: all_res.select { |r| r[:tier] == "curated" },
              auto_introspected_resource_count: all_res.count { |r| r[:tier] == "auto" },
              hint: "Pass `section: 'resources'` to list all auto-introspected HCB models, `resource: '<name>'` for full columns/associations, `section: 'actions'` for write/reveal actions, or `section: 'blazer_queries'` for institutional query definitions.",
              actions_summary: list_actions(context, query:).map { |a| { name: a[:name], effective_policy: a[:effective_policy], internal_and_reversible: a[:internal_and_reversible] } }
            }
          end
        end

        def whoami_payload(context)
          {
            user_name: context.real_user.name,
            effective_role: context.effective_role,
            pretend_is_not_admin: context.pretending_not_admin?,
            agent_connection_name: context.connection.name,
            record_scoped: context.connection.record_scoped?,
            record_scopes: context.connection.record_scopes,
            settings_url: "#{context.base_url}/admin/mcp/connections"
          }
        end

        def list_resources(query: nil)
          q = query.to_s.strip.downcase
          ResourceRegistry.all.values.filter_map do |r|
            next if q.present? && !r.name.include?(q) && !r.description.downcase.include?(q) && !r.model_class.name.downcase.include?(q)

            {
              name: r.name,
              model: r.model_class.name,
              tier: r.tier.to_s,
              description: r.description,
              lenses: r.lenses
            }
          end
        end

        def inspect_resource(context, resource_name)
          r = ResourceRegistry.find!(resource_name)
          klass = r.model_class
          policy_class = r.policy_class

          fields = (klass.column_names + (policy_class&.field_rules&.keys&.map(&:to_s) || [])).uniq.filter_map do |col|
            cls = FieldClassifier.classify(klass, col, policy_class:)
            next if cls == :forbidden # R2: credentials are never even discoverable

            col_meta = klass.columns_hash[col]
            {
              name: col,
              type: col_meta&.type&.to_s || "virtual",
              classification: cls.to_s,
              filterable: cls.in?(%i[fact ugc]) && col_meta.present?
            }
          end

          associations = klass.reflect_on_all_associations.filter_map do |a|
            next if a.polymorphic?

            target_klass = a.klass rescue nil
            next unless target_klass && !FieldClassifier.forbidden_model?(target_klass)

            {
              name: a.name.to_s,
              macro: a.macro.to_s,
              target_resource: ResourceRegistry.resource_name_for_model(target_klass)
            }
          end

          {
            resource: r.name,
            model: klass.name,
            tier: r.tier.to_s,
            description: r.description,
            lenses: r.lenses,
            searchable_columns: r.searchable_columns,
            fields:,
            associations:,
            effective_role: context.effective_role
          }
        end

        def list_actions(context, query: nil)
          q = query.to_s.strip.downcase
          ActionRegistry.requestable.filter_map do |a|
            next if q.present? && !a.name.include?(q) && !a.description.downcase.include?(q) && !a.category.include?(q)

            {
              name: a.name,
              category: a.category,
              description: a.description,
              internal_and_reversible: a.internal_and_reversible?,
              undoable: a.undoable,
              default_policy: a.default_policy,
              effective_policy: context.connection.effective_policy_for(a.name),
              required_params: a.required_params,
              optional_params: a.optional_params
            }
          end
        end

        def list_blazer_queries(context, query:, offset:)
          unless context.effective_user.auditor? && !context.connection.record_scoped?
            return {
              effective_role: context.effective_role,
              message: "Saved Blazer query definitions are only visible to staff (currently acting as #{context.effective_role}).",
              queries: []
            }
          end

          rel = Blazer::Query.order(updated_at: :desc)
          if query.present?
            like = "%#{ActiveRecord::Base.sanitize_sql_like(query.to_s)}%"
            rel = rel.where("name ILIKE ? OR description ILIKE ?", like, like)
          end

          page = rel.order(:id).offset(offset).limit(31).to_a
          {
            note: "Open the saved query in HCB to inspect its definition.",
            truncated: page.size > 30,
            next_offset: page.size > 30 ? offset + 30 : nil,
            queries: page.first(30).map do |bq|
              {
                id: bq.id,
                name: bq.name,
                description: bq.description,
                hcb_url: "#{context.base_url}/blazer/queries/#{bq.id}"
              }
            end
          }
        end

      end

    end
  end
end
