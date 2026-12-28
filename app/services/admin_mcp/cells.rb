# frozen_string_literal: true

module AdminMcp
  # Fills in cells after the query has run.
  #
  # The query never holds a hidden value. It holds a marker naming the cell, like
  # ⟦hidden users.birthday #12⟧, so filtering, sorting, joining or taking
  # substrings only ever works on the marker. Once rows are back, Ruby swaps in:
  # - text: encrypted but not sensitive, like comments
  # - link: pages whose address needs an encoded id
  # - hidden: only where a person approved this agent seeing this cell
  #
  # A marker proves nothing by itself: an agent, or a memo somebody typed, can
  # contain one. So each is checked against the agent's own tables before it's
  # filled in, as if it had asked for that row.
  class Cells
    OPEN = "⟦"
    CLOSE = "⟧"
    MARKER = /⟦(hidden|text|link) ([a-z_0-9]+)\.([a-z_0-9]+) #(\d+)⟧/

    # Values that aren't simply an attribute of the record.
    COMPUTED = {
      "users.shipping_address" => ->(user) {
        holder = user.stripe_cardholder
        holder && [holder.stripe_billing_address_line1, holder.stripe_billing_address_line2, holder.stripe_billing_address_city, holder.stripe_billing_address_state, holder.stripe_billing_address_postal_code, holder.stripe_billing_address_country].compact_blank.join(", ")
      },
    }.freeze

    attr_reader :hidden

    def initialize(catalog, reader)
      @catalog = catalog
      @reader = reader
      @hidden = Hash.new { |hash, key| hash[key] = [] }
    end

    # `only` fills in one kind and leaves the rest as markers.
    def fill(rows, only: nil)
      found = Set.new
      each_string(rows) { |text| text.scan(MARKER) { found << [$1, $2, $3, $4.to_i] if only.nil? || $1 == only } }
      return rows if found.empty?

      values = resolve(found)
      deep_map(rows) { |text| text.include?(OPEN) ? text.gsub(MARKER) { values[[$1, $2, $3, $4.to_i]] || $& } : text }
    end

    private

    def resolve(found)
      values = found.index_with(nil)

      found.group_by { |kind, table, column, _| [kind, table, column] }.each do |(kind, table_name, column_name), markers|
        ids = markers.map(&:last)

        if kind == "link"
          markers.each { |marker| values[marker] = "#{Catalog.base_url}/transactions/#{Ledger::Item.encode_id(marker.last)}" }
          next
        end

        table = @catalog.all[table_name]
        column = table&.columns_for(@catalog.access)&.find { |c| c.name == column_name }
        next unless column && column.kind == { "text" => :encrypted, "hidden" => :sensitive }[kind]

        ids = @reader.visible_ids(table_name, ids)
        approved = kind == "hidden" ? disclosures(table_name, column_name, ids) : nil
        @hidden[[table_name, column_name]].concat(ids - approved.keys) if approved
        ids &= approved.keys if approved
        next if ids.empty?

        column.model.unscoped.where(id: ids).find_each do |record|
          next if kind == "hidden" && !self.class.shareable?(@catalog.access, record, column)

          values[[kind, table_name, column_name, record.id]] = self.class.value(table_name, column, record).to_s
          approved&.fetch(record.id)&.then { |disclosure| disclosure.update_columns(read_count: disclosure.read_count + 1, last_read_at: Time.current) }
        end
      end

      values
    end

    def disclosures(table_name, column_name, ids)
      @catalog.access.connection.disclosures.current.where(table_name:, column_name:, record_id: ids).index_by(&:record_id)
    end

    class << self
      # Whether the person behind the agent can see this themselves right now.
      # A policy that declares the field decides. Otherwise it's staff, and
      # people looking at themselves.
      def shareable?(access, record, column)
        policy = "#{record.class.base_class.name}Policy".safe_constantize
        rule = policy.respond_to?(:field_rules) ? policy.field_rules[column.attribute.to_sym] : nil

        return false if rule == :secret
        return Authz.for(access.user).allowed_to?(rule, record, with: policy) if rule && rule != :public

        access.staff? || record == access.user || (record.respond_to?(:user_id) && record.user_id == access.user.id)
      end

      def value(table_name, column, record)
        computed = COMPUTED["#{table_name}.#{column.name}"]
        computed ? computed.call(record) : record.public_send(column.attribute)
      end

    end

    def each_string(value, &block)
      case value
      when String then yield value
      when Array then value.each { |item| each_string(item, &block) }
      when Hash then value.each_value { |item| each_string(item, &block) }
      end
    end

    def deep_map(value, &block)
      case value
      when String then yield value
      when Array then value.map { |item| deep_map(item, &block) }
      when Hash then value.transform_values { |item| deep_map(item, &block) }
      else value
      end
    end

  end
end
