# frozen_string_literal: true

module AdminMcpService
  # Evaluates read-only Plan Mode operations:
  # - `fetch`: retrieve 1 record or a filtered/paginated batch with optional `review_context` lens
  # - `search`: cross-resource search respecting R8 pretend mode & R6 scopes
  # - `aggregate`: policy-scoped ActiveRecord/Arel analytics (GROUP BY, date buckets, sums, counts, avg duration)
  # - `history`: PaperTrail::Version & PublicActivity audit history scoped to authorized records
  # - `triage_queue`: 1-call overview for Core Job #2 ("What needs my attention today?")
  class QueryEngine
    MAX_LIMIT = 100
    DEFAULT_LIMIT = 25

    ALLOWED_OPS = %w[eq neq gt gte lt lte in not_in contains is_null not_null after before].freeze
    ALLOWED_BUCKETS = %w[day week month year].freeze

    # L4 improvement (from Check #5 fresh-agent telemetry audit):
    # Normalize `amount_cents` -> `amount` on Disbursement & AchTransfer so agents
    # don't hit schema drift errors across HCB's inconsistent money column naming.
    COLUMN_ALIASES = {
      "Disbursement" => { "amount_cents" => "amount" },
      "AchTransfer"  => { "amount_cents" => "amount" }
    }.freeze

    def initialize(context:)
      @context = context
    end

    def execute_fetch(step)
      resource_def = ResourceRegistry.find!(step["resource"])
      rel = ResourceRegistry.authorized_relation(resource_def, @context)
      lens = step["lens"].presence || (step["id"].present? ? "detail" : "summary")

      # Single-record lookup (by ID, public_id, slug, email, or HCB URL)
      if step["id"].present?
        record = resource_def.id_resolver.call(step["id"])
        return { found: false, resource: resource_def.name, id: step["id"], message: "Record not found." } if record.nil?

        # Verify record is inside authorized relation AND policy allows viewing
        unless record_authorized_for_read?(record, resource_def, rel)
          raise Errors::NotAuthorized, "Not authorized to view #{resource_def.name} '#{step['id']}' under current role/scope (#{@context.effective_role})."
        end

        serializer = Serializer.new(context: @context, resource_def:)
        return {
          found: true,
          record: serializer.serialize_one(record, lens:)
        }
      end

      # Batch / list lookup
      rel = apply_filters(rel, resource_def, step["where"])
      rel = apply_ordering(rel, resource_def, step["order_by"])

      total_count = rel.count
      offset = [step["offset"].to_i, 0].max
      limit = [[(step["limit"] || DEFAULT_LIMIT).to_i, 1].max, MAX_LIMIT].min

      records = rel.offset(offset).limit(limit).to_a
      # Filter individually through ActionPolicy for fine-grained policy parity (R1/R3/R8)
      records = records.select { |r| record_policy_allows_show?(r, resource_def) }

      serializer = Serializer.new(context: @context, resource_def:)
      items = serializer.serialize_many(records, lens:)

      {
        resource: resource_def.name,
        lens:,
        records: items,
        pagination: {
          returned: items.size,
          total_matching: total_count,
          offset:,
          limit:,
          truncated: (offset + limit) < total_count,
          next_offset: (offset + limit) < total_count ? offset + limit : nil,
          how_to_get_more: (offset + limit) < total_count ? "Re-run with offset: #{offset + limit}, limit: #{limit}" : nil
        }.compact
      }
    end

    def execute_search(step)
      query = step["query"].to_s.strip
      raise Errors::InvalidPlan, "`search` requires a non-empty `query`" if query.blank?

      target_resources = Array(step["resources"]).presence || %w[organizations users disbursements ach_transfers card_grants stripe_cards transactions]
      limit_per_resource = [[(step["limit_per_resource"] || step["limit"] || 5).to_i, 1].max, 25].min

      offset = [step["offset"].to_i, 0].max
      more = []
      matches = {}
      total_found = 0

      target_resources.each do |res_name|
        resource_def = ResourceRegistry.find(res_name)
        next unless resource_def

        rel = ResourceRegistry.authorized_relation(resource_def, @context)
        cols = resource_def.searchable_columns.reject do |col|
          FieldClassifier.classify(resource_def.model_class, col, policy_class: resource_def.policy_class).in?(%i[forbidden sensitive])
        end
        next if cols.empty?

        table = resource_def.model_class.arel_table
        condition = cols.map { |c| table[c].matches("%#{ActiveRecord::Base.sanitize_sql_like(query)}%") }.reduce(:or)
        records = rel.where(condition).order(:id).offset(offset).limit(limit_per_resource + 1).to_a
        more << resource_def.name if records.length > limit_per_resource
        records = records.first(limit_per_resource)
        records = records.select { |r| record_policy_allows_show?(r, resource_def) }
        next if records.empty?

        serializer = Serializer.new(context: @context, resource_def:)
        matches[resource_def.name] = serializer.serialize_many(records, lens: "summary")
        total_found += records.size
      end

      {
        query:,
        total_found:,
        truncated: more.any?,
        next_offset: more.any? ? offset + limit_per_resource : nil,
        how_to_get_more: more.any? ? "Repeat search with offset #{offset + limit_per_resource} for #{more.join(', ')}." : nil,
        matches:
      }
    end

    # R4: Policy-scoped ActiveRecord/Arel aggregations (answers Blazer-style analytics
    # while still honoring R8 pretend-mode, R6 record scopes, and R2/R7 field guards).
    def execute_aggregate(step)
      resource_def = ResourceRegistry.find!(step["resource"])
      klass = resource_def.model_class
      rel = reporting_relation(resource_def)

      # Optional safe joins by declared ActiveRecord association name
      Array(step["joins"]).each do |assoc_name|
        assoc = klass.reflect_on_association(assoc_name.to_sym)
        raise Errors::InvalidPlan, "Unknown association '#{assoc_name}' on #{resource_def.name}" unless assoc
        if FieldClassifier.forbidden_model?(assoc.klass)
          raise Errors::ForbiddenCredential, "Cannot join forbidden credential table '#{assoc_name}' (R2)."
        end

        target = ResourceRegistry.find!(ResourceRegistry.resource_name_for_model(assoc.klass))
        rel = rel.joins(assoc.name).merge(reporting_relation(target).reorder(nil))
      end

      rel = apply_filters(rel, resource_def, step["where"])

      group_specs = Array(step["group_by"])
      metric_specs = Array(step["metrics"]).presence || [{ "op" => "count", "as" => "count" }]
      limit = [[(step["limit"] || 50).to_i, 1].max, 200].min

      select_nodes = []
      group_nodes = []
      column_labels = []
      alias_nodes = {}

      group_specs.each do |g|
        if g.is_a?(Hash)
          field = g["field"].to_s
          bucket = g["bucket"].to_s
          raise Errors::InvalidPlan, "Unsupported date bucket '#{bucket}'. Allowed: #{ALLOWED_BUCKETS.join(', ')}" unless ALLOWED_BUCKETS.include?(bucket)

          col = resolve_safe_arel_column(klass, field, resource_def.policy_class)
          alias_name = g["as"].presence || "#{field.tr('.', '_')}_#{bucket}"
          expr = Arel::Nodes::NamedFunction.new("DATE_TRUNC", [Arel::Nodes.build_quoted(bucket), col])
          select_nodes << expr.as(quote_alias(alias_name))
          group_nodes << expr
          column_labels << alias_name
          alias_nodes[alias_name] = expr
        else
          col = resolve_safe_arel_column(klass, g.to_s, resource_def.policy_class)
          alias_name = g.to_s.tr(".", "_")
          select_nodes << col.as(quote_alias(alias_name))
          group_nodes << col
          column_labels << alias_name
          alias_nodes[alias_name] = col
        end
      end

      metric_specs.each do |m|
        op = m["op"].to_s.downcase
        alias_name = m["as"].presence || "#{op}_#{m['field'] || 'rows'}".tr(".", "_")

        expr = case op
               when "count"
                 Arel.star.count
               when "count_distinct"
                 resolve_safe_arel_column(klass, m["field"].to_s, resource_def.policy_class).count(true)
               when "sum"
                 col = resolve_safe_arel_column(klass, m["field"].to_s, resource_def.policy_class)
                 Arel::Nodes::NamedFunction.new("COALESCE", [col.sum, Arel::Nodes.build_quoted(0)])
               when "avg"
                 resolve_safe_arel_column(klass, m["field"].to_s, resource_def.policy_class).average
               when "min"
                 resolve_safe_arel_column(klass, m["field"].to_s, resource_def.policy_class).minimum
               when "max"
                 resolve_safe_arel_column(klass, m["field"].to_s, resource_def.policy_class).maximum
               when "avg_duration_hours"
                 start_col = resolve_safe_arel_column(klass, m["start_field"].to_s, resource_def.policy_class)
                 end_col = resolve_safe_arel_column(klass, m["end_field"].to_s, resource_def.policy_class)
                 epoch = Arel::Nodes::Extract.new(Arel::Nodes::Subtraction.new(end_col, start_col), :epoch)
                 Arel::Nodes::NamedFunction.new("AVG", [Arel::Nodes::Division.new(epoch, Arel::Nodes.build_quoted(3600.0))])
               else
                 raise Errors::InvalidPlan, "Unsupported metric op '#{op}'. Allowed: count, count_distinct, sum, avg, min, max, avg_duration_hours."
               end

        select_nodes << expr.as(quote_alias(alias_name))
        column_labels << alias_name
        alias_nodes[alias_name] = expr
      end

      agg_rel = rel.reorder(nil).select(*select_nodes)
      agg_rel = agg_rel.group(*group_nodes) if group_nodes.any?

      if step["order_by"].present?
        order_col = step["order_by"]["field"].to_s
        order_dir = step["order_by"]["direction"].to_s.downcase == "asc" ? :asc : :desc
        if (order_expr = alias_nodes[order_col])
          direction_node = order_dir == :asc ? Arel::Nodes::Ascending.new(order_expr) : Arel::Nodes::Descending.new(order_expr)
          agg_rel = agg_rel.order(Arel::Nodes::NullsLast.new(direction_node))
        end
      elsif group_nodes.any?
        default_expr = alias_nodes[column_labels.last]
        agg_rel = agg_rel.order(Arel::Nodes::NullsLast.new(Arel::Nodes::Descending.new(default_expr)))
      end

      offset = [step["offset"].to_i, 0].max
      group_nodes.each { |group| agg_rel = agg_rel.order(group) }
      rows = ActiveRecord::Base.connection.select_all(agg_rel.offset(offset).limit(limit + 1).to_sql).to_a
      truncated = rows.size > limit
      rows = rows.first(limit)

      {
        resource: resource_def.name,
        effective_role: @context.effective_role,
        record_scoped: @context.connection.record_scoped?,
        columns: column_labels,
        rows: rows.map { |r| r.transform_values { |v| v.is_a?(BigDecimal) ? v.to_f : v } },
        truncated:,
        next_offset: truncated ? offset + limit : nil,
        how_to_get_more: truncated ? "Repeat aggregate with offset #{offset + limit}." : nil,
        row_count: rows.size
      }
    end

    # History queries (Blazer pattern #3: "when was this card locked?")
    def execute_history(step)
      resource_def = ResourceRegistry.find!(step["resource"])
      rel = ResourceRegistry.authorized_relation(resource_def, @context)
      limit = [[(step["limit"] || 25).to_i, 1].max, 100].min

      if step["id"].present?
        record = resource_def.id_resolver.call(step["id"])
        return { found: false, events: [] } if record.nil?
        unless record_authorized_for_read?(record, resource_def, rel)
          raise Errors::NotAuthorized, "Not authorized to view history for #{resource_def.name} '#{step['id']}'."
        end

        rel = rel.where(id: record.id)
      end

      klass = resource_def.model_class
      offset = [step["offset"].to_i, 0].max
      versions = PaperTrail::Version.where(item_type: klass.base_class.name, item_id: rel.reorder(nil).select(:id))
                                    .order(created_at: :desc, id: :desc)
      versions = versions.where(event: step["event"].to_s) if step["event"].present?
      page = versions.offset(offset).limit(limit + 1).to_a
      records = rel.where(id: page.map(&:item_id)).index_by(&:id)
      events = page.first(limit).filter_map do |version|
        target = records[version.item_id]
        next unless target && record_policy_allows_show?(target, resource_def)

        event = serialize_version(version, klass, resource_def.policy_class)
        next if step["changed_field"].present? && !event[:changed_fields].include?(step["changed_field"].to_s)

        event.merge(hcb_url: resource_def.url_builder.call(target, @context.base_url))
      end
      {
        resource: resource_def.name,
        id: step["id"],
        hcb_url: record && resource_def.url_builder.call(record, @context.base_url),
        events:,
        truncated: page.size > limit,
        next_offset: page.size > limit ? offset + limit : nil,
        how_to_get_more: page.size > limit ? "Repeat history with offset #{offset + limit}." : nil
      }.compact
    end

    # Core Job #2: Triage ("What needs my attention today, and what should I look at first?")
    def execute_triage_queue(step)
      offset = [step["offset"].to_i, 0].max
      unless @context.effective_user.auditor?
        return {
          effective_role: @context.effective_role,
          message: "Admin triage queue is only available to staff (currently acting as #{@context.effective_role}).",
          your_pending_mcp_requests: pending_mcp_requests_summary(offset),
          pagination: triage_pagination(offset, pending_requests.count)
        }
      end

      disb_def = ResourceRegistry.find!("disbursements")
      ach_def = ResourceRegistry.find!("ach_transfers")

      pending_disb = ResourceRegistry.authorized_relation(disb_def, @context)
                                     .where(aasm_state: %w[reviewing pending])
                                     .order(amount: :desc, created_at: :asc, id: :asc)
                                     .offset(offset).limit(15)

      pending_ach = ResourceRegistry.authorized_relation(ach_def, @context)
                                    .where(aasm_state: %w[pending reviewing])
                                    .order(amount: :desc, created_at: :asc, id: :asc)
                                    .offset(offset).limit(15)

      summary = {
        pending_disbursements_count: pending_disb.except(:order, :limit, :offset).count,
        pending_ach_transfers_count: pending_ach.except(:order, :limit, :offset).count,
        pending_mcp_approval_requests_count: pending_requests.count
      }
      {
        effective_role: @context.effective_role,
        summary:,
        pagination: triage_pagination(offset, summary.values.max),
        top_pending_disbursements: Serializer.new(context: @context, resource_def: disb_def).serialize_many(pending_disb.to_a, lens: "summary"),
        top_pending_ach_transfers: Serializer.new(context: @context, resource_def: ach_def).serialize_many(pending_ach.to_a, lens: "summary"),
        pending_mcp_requests: pending_mcp_requests_summary(offset)
      }
    end

    private

    def triage_pagination(offset, count)
      more = count > offset + 15
      { truncated: more, next_offset: more ? offset + 15 : nil, how_to_get_more: more ? "Repeat triage with offset #{offset + 15}." : nil }.compact
    end

    def pending_requests
      scope = AdminMcp::Request.awaiting_review
      return scope.where(connection: @context.connection) if @context.connection.record_scoped? || @context.pretending_not_admin?

      @context.effective_user.admin? ? scope : scope.where(requester: @context.real_user)
    end

    def pending_mcp_requests_summary(offset)
      pending_requests.order(created_at: :desc, id: :desc).offset(offset).limit(15).map do |req|
        {
          request_uid: req.request_uid,
          title: req.summary_title,
          risk_level: req.risk_level,
          age_seconds: req.age_seconds,
          approval_url: "#{@context.base_url}/admin/mcp/requests/#{req.request_uid}"
        }
      end
    end

    # Apply the same record policy to totals as to individual fetches. Keep the
    # indexable relation for staff resources without a show rule.
    def reporting_relation(resource)
      relation = ResourceRegistry.authorized_relation(resource, @context)
      if @context.effective_user.auditor?
        return relation unless resource.policy_class&.method_defined?(:show?)
        # These show rules grant staff read access unconditionally.
        return relation if resource.model_class.in?([Event, User, Disbursement, AchTransfer, CardGrant, StripeCard, Donation, Invoice, Tag, CanonicalTransaction])
      end

      ids = relation.reorder(nil).find_each.filter_map do |record|
        record.id if @context.connection.allows_record_scope?(record) && record_policy_allows_show?(record, resource)
      end
      relation.where(id: ids)
    end

    def record_authorized_for_read?(record, resource_def, authorized_rel)
      return false unless @context.connection.allows_record_scope?(record)
      return false unless authorized_rel.where(id: record.id).exists?

      record_policy_allows_show?(record, resource_def)
    end

    def record_policy_allows_show?(record, resource_def)
      policy_class = resource_def.policy_class
      return true unless policy_class

      if policy_class.method_defined?(:show?)
        @context.allowed_to?(:show?, record, with: policy_class)
      else
        @context.effective_user.auditor?
      end
    rescue ActionPolicy::UnknownRule
      @context.effective_user.auditor?
    end

    def apply_filters(rel, resource_def, filters)
      return rel if filters.blank?

      klass = resource_def.model_class
      filter_list = if filters.is_a?(Hash)
                      filters.map { |k, v| { "field" => k.to_s, "op" => "eq", "value" => v } }
                    else
                      Array(filters)
                    end

      filter_list.each do |f|
        field = f["field"].to_s
        op = (f["op"] || "eq").to_s.downcase
        val = resolve_relative_value(f["value"])
        raise Errors::InvalidPlan, "Unsupported filter op '#{op}'" unless ALLOWED_OPS.include?(op)

        if klass == CardGrant && field == "has_restrictions"
          unless op == "eq" && [true, false].include?(val)
            raise Errors::InvalidPlan, "Use true or false for has_restrictions."
          end

          ids = rel.reorder(nil).includes(:card_grant_setting).find_each.filter_map do |grant|
            grant.id if ResourceRegistry.grant_restricted?(grant) == val
          end
          rel = rel.where(id: ids)
          next
        end

        col = resolve_safe_arel_column(klass, field, resource_def.policy_class)

        rel = case op
              when "eq" then rel.where(col.eq(val))
              when "neq" then rel.where(col.not_eq(val))
              when "gt", "after" then rel.where(col.gt(val))
              when "gte" then rel.where(col.gteq(val))
              when "lt", "before" then rel.where(col.lt(val))
              when "lte" then rel.where(col.lteq(val))
              when "in" then rel.where(col.in(Array(val)))
              when "not_in" then rel.where(col.not_in(Array(val)))
              when "contains" then rel.where(col.matches("%#{ActiveRecord::Base.sanitize_sql_like(val.to_s)}%"))
              when "is_null" then rel.where(col.eq(nil))
              when "not_null" then rel.where(col.not_eq(nil))
              end
      end

      rel
    end

    def apply_ordering(rel, resource_def, order_by)
      klass = resource_def.model_class
      if order_by.is_a?(Hash) && order_by["field"].present?
        col = resolve_safe_arel_column(klass, order_by["field"].to_s, resource_def.policy_class)
        order_node = order_by["direction"].to_s.downcase == "asc" ? col.asc : col.desc
        rel.reorder(Arel::Nodes::NullsLast.new(order_node)).order(:id)
      elsif klass.column_names.include?("created_at")
        rel.reorder(created_at: :desc, id: :desc)
      else
        rel.order(id: :desc)
      end
    end

    # Validates a column reference (either `col` or `assoc.col`) against schema + R2/R7 field guards.
    # Prevents SQL injection AND prevents filtering/grouping on forbidden/sensitive columns!
    def resolve_safe_arel_column(klass, field_ref, policy_class)
      if field_ref.include?(".")
        assoc_name, col_name = field_ref.split(".", 2)
        assoc = klass.reflect_on_association(assoc_name.to_sym)
        raise Errors::InvalidPlan, "Unknown association '#{assoc_name}' on #{klass.name}" unless assoc

        target_klass = assoc.klass
        col_name = COLUMN_ALIASES.dig(target_klass.name, col_name.to_s) || col_name.to_s
        target_policy = FieldClassifier.policy_class_for(target_klass)
        validate_column_safe!(target_klass, col_name, target_policy)
        target_klass.arel_table[col_name]
      else
        col_name = COLUMN_ALIASES.dig(klass.name, field_ref.to_s) || field_ref.to_s
        validate_column_safe!(klass, col_name, policy_class)
        klass.arel_table[col_name]
      end
    end

    def validate_column_safe!(klass, col_name, policy_class)
      classification = FieldClassifier.classify(klass, col_name, policy_class:)
      if classification == :forbidden
        raise Errors::ForbiddenCredential, "Column '#{klass.name}##{col_name}' is a forbidden credential and cannot be queried (R2)."
      end
      if classification == :sensitive
        raise Errors::NotAuthorized, "Column '#{klass.name}##{col_name}' is sensitive and cannot be filtered or grouped directly without approval (R7)."
      end

      unless klass.column_names.include?(col_name.to_s)
        suggestions = did_you_mean(col_name.to_s, klass.column_names)
        hint = suggestions.any? ? " Did you mean: #{suggestions.join(', ')}?" : ""
        raise Errors::InvalidPlan, "Unknown column '#{col_name}' on #{klass.name}.#{hint}"
      end
    end

    def did_you_mean(input, candidates)
      checker = DidYouMean::SpellChecker.new(dictionary: candidates)
      checker.correct(input).first(3)
    rescue
      []
    end

    def resolve_relative_value(val)
      return val unless val.is_a?(String)

      if (m = val.match(/\A-(\d+)([dhmy])\z/))
        n = m[1].to_i
        case m[2]
        when "d" then n.days.ago
        when "h" then n.hours.ago
        when "m" then n.months.ago
        when "y" then n.years.ago
        end
      else
        val
      end
    end

    def quote_alias(name)
      safe = name.to_s.gsub(/[^a-zA-Z0-9_]/, "_")
      ActiveRecord::Base.connection.quote_column_name(safe)
    end

    def serialize_version(version, model_class, policy_class)
      raw_changes = version.respond_to?(:changeset) ? (version.changeset || {}) : {}
      safe_changes = {}
      redacted_changed = []

      raw_changes.each do |col, (before_val, after_val)|
        cls = FieldClassifier.classify(model_class, col, policy_class:)
        case cls
        when :forbidden then next
        when :sensitive then redacted_changed << col
        else safe_changes[col] = { from: before_val, to: after_val }
        end
      end

      {
        version_id: version.id,
        event: version.event,
        whodunnit: version.whodunnit,
        created_at: version.created_at&.iso8601,
        changed_fields: (safe_changes.keys + redacted_changed).uniq,
        changes: safe_changes,
        redacted_changed_fields: redacted_changed.presence
      }.compact
    end

  end
end
