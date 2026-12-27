# frozen_string_literal: true

module McpService
  # list_transactions' `query` is a Ledger::Query filter, except that two of its
  # fields name things the way MCP shows them, since MCP never shows what
  # Ledger::Query takes for them: `tag` takes a tag's public ID rather than
  # Tag#id, and `type` takes a key of SetLedgerFilters::TYPE_PREDICATES rather
  # than linked_object_type's class names. This rewrites those two wherever they
  # appear and leaves everything else for Ledger::Query to validate.
  class QueryTranslator
    # Each type with the classes it covers (mailed_check is both Check and IncreaseCheck).
    TYPES = SetLedgerFilters::TYPE_PREDICATES.transform_values { |predicate| Array(predicate[:"$in"] || predicate.fetch(:"$eq")) }.freeze

    # The type each class is filtered as, so a transaction can show the value its
    # `type` filter takes. Bank account transactions and the classes no type
    # covers (e.g. StripeServiceFee) have none.
    TYPE_BY_CLASS = TYPES.flat_map { |type, classes| classes.map { |klass| [klass, type] } }.to_h.freeze

    # `tags` are the tags of the organizations being searched.
    def initialize(tags:)
      @tags = tags
    end

    def translate(query)
      # Bounds the walk below. Ledger::Query checks the translated query again.
      Ledger::Query.validate_complexity!(query)

      translate_conditions(query)
    end

    private

    def translate_conditions(conditions)
      conditions.to_h do |key, value|
        case key.to_s
        when "$and", "$or", "$nor"
          [key, translate_branches(value)]
        when "tag"
          [key, translate_tag(value)]
        when "type"
          [:linked_object_type, translate_type(value)]
        when "linked_object_type"
          # `type` becomes this field, so the two would collide in one hash.
          raise Tools::InvalidArgument, "Invalid field name: linked_object_type (filter by type instead)"
        else
          [key, value]
        end
      end
    end

    # A malformed branch is left for Ledger::Query to reject.
    def translate_branches(branches)
      return branches unless branches.is_a?(Array)

      branches.map { |branch| branch.is_a?(Hash) ? translate_conditions(branch) : branch }
    end

    # Ledger::Query only takes $eq on tag and rejects every other operator itself.
    def translate_tag(value)
      return tag_id(value) unless value.is_a?(Hash)

      value.to_h { |operator, operand| [operator, operator.to_s == "$eq" ? tag_id(operand) : operand] }
    end

    def tag_id(public_id)
      # Only the searched organizations' tags resolve, so another organization's
      # tag reads exactly like one that doesn't exist.
      tag = @tags.find_by_public_id(public_id)
      raise Tools::InvalidArgument, "Unknown tag: #{public_id.to_json}. Use a tag's id (tag_...) from list_filter_values or a transaction's tags." if tag.nil?

      tag.id
    end

    # Every operator becomes the class names it matches. Several operators on one
    # field all have to hold, so their names intersect.
    def translate_type(value)
      operators = value.is_a?(Hash) ? value : { "$eq": value }

      { "$in": operators.map { |operator, operand| type_class_names(operator, operand) }.reduce(:&) }
    end

    def type_class_names(operator, operand)
      case operator.to_s
      when "$eq"
        type_classes(operand)
      when "$in"
        raise Tools::InvalidArgument, "$in requires an array operand" unless operand.is_a?(Array)

        operand.flat_map { |type| type_classes(type) }
      else
        raise Tools::InvalidArgument, "Unsupported comparison operator for type: #{operator}"
      end
    end

    def type_classes(type)
      TYPES.fetch(type) { raise Tools::InvalidArgument, "Unknown type: #{type.to_json}. Types: #{TYPES.keys.join(", ")}." }
    end

  end
end
