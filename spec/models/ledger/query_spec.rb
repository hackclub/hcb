# frozen_string_literal: true

require "rails_helper"

RSpec.describe Ledger::Query, type: :model do
  # Shared test dataset - created once and reused across all tests
  # Using a dedicated ledger for isolation from existing DB data
  let_it_be(:test_event) { create(:event) }
  let_it_be(:test_ledger) { test_event.ledger }

  # Dataset designed to cover all operator edge cases:
  # - Varying amounts: 0, 100, 150, 200, 300, 500 (plus duplicate 100)
  # - Varying memos: "zero item", "alpha payment", "alpha refund", "beta refund", "beta payment", "gamma payment", "delta payment"
  # - Varying dates: spread across Jan-Mar 2024
  # Note: memo is required by validation, so we can't test null on memo directly
  let_it_be(:item_a) { create_mapped_item(amount_cents: 0,   memo: "zero item",      datetime: Date.new(2024, 1, 1)) }
  let_it_be(:item_b) { create_mapped_item(amount_cents: 100, memo: "alpha payment",  datetime: Date.new(2024, 1, 2)) }
  let_it_be(:item_c) { create_mapped_item(amount_cents: 150, memo: "alpha refund",   datetime: Date.new(2024, 1, 3)) }
  let_it_be(:item_d) { create_mapped_item(amount_cents: 200, memo: "beta refund",    datetime: Date.new(2024, 2, 1)) }
  let_it_be(:item_e) { create_mapped_item(amount_cents: 300, memo: "beta payment",   datetime: Date.new(2024, 2, 15)) }
  let_it_be(:item_f) { create_mapped_item(amount_cents: 500, memo: "gamma payment",  datetime: Date.new(2024, 3, 1)) }
  let_it_be(:item_g) { create_mapped_item(amount_cents: 100, memo: "delta payment",  datetime: Date.new(2024, 3, 15)) }

  # The items are created once for the file (let_it_be); each example's
  # changes to them roll back with its transaction. Load the refound ledger
  # up front, as the per-example setup used to, so query-count examples
  # don't count its lookup.
  before { test_ledger }

  def create_mapped_item(**attrs)
    item = create(:ledger_item, **attrs)
    Ledger::Mapping.create(ledger: test_ledger, ledger_item: item, on_primary_ledger: true)
    # refresh! (triggered on create and on mapping) recomputes memo and
    # amount_cents from canonical transactions, which these items don't have.
    # Pin the intended values, bypassing callbacks. Also pin ct_count to 1 so
    # these items don't get filtered out as empty (see Ledger::Query#execute).
    item.update_columns(ct_count: 1, **attrs)
    item
  end

  def execute_query(query)
    described_class.new(query).execute(ledgers: [test_ledger.id])
  end

  def ids_of(*items)
    items.map(&:id)
  end

  def count_queries
    count = 0
    subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
      count += 1 unless payload[:name].to_s.match?(/SCHEMA|TRANSACTION/)
    end
    yield
    count
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber)
  end

  describe "predicates" do
    context "numeric comparisons" do
      it "$gt generates greater than" do
        result = execute_query({ amount_cents: { "$gt" => 100 } })

        expect(result.to_sql).to match(/"amount_cents" > 100/)
        expect(result.pluck(:id)).to match_array(ids_of(item_c, item_d, item_e, item_f))
      end

      it "$lt generates less than" do
        result = execute_query({ amount_cents: { "$lt" => 200 } })

        expect(result.to_sql).to match(/"amount_cents" < 200/)
        expect(result.pluck(:id)).to match_array(ids_of(item_a, item_b, item_c, item_g))
      end

      it "$gte generates greater than or equal" do
        result = execute_query({ amount_cents: { "$gte" => 100 } })

        expect(result.to_sql).to match(/"amount_cents" >= 100/)
        expect(result.pluck(:id)).to match_array(ids_of(item_b, item_c, item_d, item_e, item_f, item_g))
      end

      it "$lte generates less than or equal" do
        result = execute_query({ amount_cents: { "$lte" => 100 } })

        expect(result.to_sql).to match(/"amount_cents" <= 100/)
        expect(result.pluck(:id)).to match_array(ids_of(item_a, item_b, item_g))
      end

      it "combines multiple operators on same field with AND (range query)" do
        result = execute_query({ amount_cents: { "$gt" => 100, "$lt" => 300 } })

        expect(result.to_sql).to match(/"amount_cents" > 100/)
        expect(result.to_sql).to match(/"amount_cents" < 300/)
        expect(result.pluck(:id)).to match_array(ids_of(item_c, item_d))
      end
    end

    context "datetime comparisons" do
      # Item datetimes: a-c in Jan 2024, d-e in Feb, f-g in Mar. Boundaries sit
      # between item days so time-zone offsets can't flip the results.
      it "$gte with an ISO 8601 string" do
        result = execute_query({ datetime: { "$gte" => "2024-01-20" } })

        expect(result.pluck(:id)).to match_array(ids_of(item_d, item_e, item_f, item_g))
      end

      it "$lt with a Date object" do
        result = execute_query({ datetime: { "$lt" => Date.new(2024, 1, 20) } })

        expect(result.pluck(:id)).to match_array(ids_of(item_a, item_b, item_c))
      end

      it "combines bounds into a range" do
        result = execute_query({ datetime: { "$gte" => "2024-01-20", "$lt" => "2024-03-10" } })

        expect(result.pluck(:id)).to match_array(ids_of(item_d, item_e, item_f))
      end

      it "raises on a non-ISO 8601 string" do
        expect {
          execute_query({ datetime: { "$gte" => "not-a-date" } })
        }.to raise_error(Ledger::Query::Error, /Invalid ISO 8601/)
      end
    end

    context "equality" do
      it "implicit equality" do
        result = execute_query({ amount_cents: 100 })

        expect(result.to_sql).to match(/"amount_cents" = 100/)
        expect(result.pluck(:id)).to match_array(ids_of(item_b, item_g))
      end

      it "$eq explicit equality" do
        result = execute_query({ amount_cents: { "$eq" => 100 } })

        expect(result.to_sql).to match(/"amount_cents" = 100/)
        expect(result.pluck(:id)).to match_array(ids_of(item_b, item_g))
      end

      it "$ne generates not equal" do
        result = execute_query({ amount_cents: { "$ne" => 100 } })

        expect(result.to_sql).to match(/"amount_cents" != 100/)
        expect(result.pluck(:id)).to match_array(ids_of(item_a, item_c, item_d, item_e, item_f))
      end
    end

    context "string equality" do
      it "matches exact string with implicit equality" do
        result = execute_query({ memo: "alpha payment" })

        expect(result.to_sql).to match(/"memo" = 'alpha payment'/)
        expect(result.pluck(:id)).to match_array(ids_of(item_b))
      end

      it "$eq matches exact string" do
        result = execute_query({ memo: { "$eq" => "beta refund" } })

        expect(result.to_sql).to match(/"memo" = 'beta refund'/)
        expect(result.pluck(:id)).to match_array(ids_of(item_d))
      end

      it "$ne excludes exact string" do
        result = execute_query({ memo: { "$ne" => "gamma payment" } })

        expect(result.to_sql).to match(/"memo" != 'gamma payment'/)
        expect(result.pluck(:id)).to match_array(ids_of(item_a, item_b, item_c, item_d, item_e, item_g))
      end
    end

    context "string comparisons" do
      it "$gt compares strings lexicographically" do
        result = execute_query({ memo: { "$gt" => "delta payment" } })

        # Only "gamma payment" and "zero item" sort after "delta payment".
        expect(result.pluck(:id)).to match_array(ids_of(item_f, item_a))
      end

      it "$lte compares strings lexicographically" do
        result = execute_query({ memo: { "$lte" => "alpha refund" } })

        expect(result.pluck(:id)).to match_array(ids_of(item_b, item_c))
      end
    end

    context "array operators" do
      it "$in generates IN clause" do
        result = execute_query({ amount_cents: { "$in" => [100, 300] } })

        expect(result.to_sql).to match(/"amount_cents" IN \(100, 300\)/)
        expect(result.pluck(:id)).to match_array(ids_of(item_b, item_e, item_g))
      end

      it "$nin generates NOT IN clause" do
        result = execute_query({ amount_cents: { "$nin" => [0, 500] } })

        expect(result.to_sql).to match(/"amount_cents" NOT IN \(0, 500\)/)
        expect(result.pluck(:id)).to match_array(ids_of(item_b, item_c, item_d, item_e, item_g))
      end
    end

    context "null handling (SQL generation only)" do
      # Note: All permitted columns (memo, amount_cents, datetime) are required by model validation
      # These tests verify correct SQL generation without record assertions
      it "implicit null generates IS NULL" do
        result = execute_query({ memo: nil })
        expect(result.to_sql).to match(/"memo" IS NULL/)
      end

      it "$eq null generates IS NULL" do
        result = execute_query({ memo: { "$eq" => nil } })
        expect(result.to_sql).to match(/"memo" IS NULL/)
      end

      it "$ne null generates IS NOT NULL" do
        result = execute_query({ memo: { "$ne" => nil } })
        expect(result.to_sql).to match(/"memo" IS NOT NULL/)
      end
    end

    context "$ne / $nin on a nullable column (MongoDB null semantics)" do
      # linked_object_type is nullable and NULL for every shared item. MongoDB's
      # $ne/$nin match documents where the field is missing/null, unlike a bare
      # SQL != / NOT IN, which drops NULL rows.
      before { item_b.update_columns(linked_object_type: "Invoice") }

      it "$ne includes rows where the column is NULL" do
        result = execute_query({ linked_object_type: { "$ne" => "Invoice" } })

        expect(result.pluck(:id)).to match_array(ids_of(item_a, item_c, item_d, item_e, item_f, item_g))
      end

      it "$nin includes rows where the column is NULL" do
        result = execute_query({ linked_object_type: { "$nin" => ["Invoice"] } })

        expect(result.pluck(:id)).to match_array(ids_of(item_a, item_c, item_d, item_e, item_f, item_g))
      end
    end

    context "$search" do
      def search(query) = execute_query({ memo: { "$search" => query } }).pluck(:id)

      it "matches a partial word" do
        expect(search("alph")).to match_array(ids_of(item_b, item_c))
        expect(search("pha yme")).to eq([item_b.id])
      end

      it "composes substring matching with $not and $nor" do
        predicate = { "$search" => "yme" }
        expected = ids_of(item_a, item_c, item_d)
        expect(execute_query({ memo: { "$not" => predicate } }).pluck(:id)).to match_array(expected)
        expect(execute_query({ "$nor" => [{ memo: predicate }] }).pluck(:id)).to match_array(expected)
      end

      it "requires every word, in any order and any case" do
        expect(search("PAYMENT alpha")).to match_array(ids_of(item_b))
      end

      it "matches a two-character word" do
        expect(search("pa")).to match_array(ids_of(item_b, item_e, item_f, item_g))
      end

      it "matches straight and curly apostrophes interchangeably" do
        straight = create_mapped_item(amount_cents: 1, memo: "JOE'S PIZZA", datetime: Date.new(2024, 4, 1))
        curly = create_mapped_item(amount_cents: 1, memo: "JOE’S PIZZA", datetime: Date.new(2024, 4, 1))

        expect(search("joe's")).to match_array(ids_of(straight, curly))
        expect(search("joe’s")).to match_array(ids_of(straight, curly))
      end

      it "matches LIKE metacharacters literally" do
        percent = create_mapped_item(amount_cents: 1, memo: "100% refund", datetime: Date.new(2024, 4, 1))
        create_mapped_item(amount_cents: 1, memo: "1000 refund", datetime: Date.new(2024, 4, 1))
        underscore = create_mapped_item(amount_cents: 1, memo: "a_b", datetime: Date.new(2024, 4, 1))
        create_mapped_item(amount_cents: 1, memo: "axb", datetime: Date.new(2024, 4, 1))
        backslash = create_mapped_item(amount_cents: 1, memo: "c\\d", datetime: Date.new(2024, 4, 1))
        create_mapped_item(amount_cents: 1, memo: "cd", datetime: Date.new(2024, 4, 1))

        expect(search("100%")).to match_array(ids_of(percent))
        expect(search("a_b")).to match_array(ids_of(underscore))
        expect(search("c\\d")).to match_array(ids_of(backslash))
      end

      it "matches nothing when the query has no searchable words" do
        expect(search("   ")).to be_empty
        expect(search("...")).to be_empty
        expect(search("a")).to be_empty
      end

      it "adds nothing to $or when the query has no searchable words" do
        result = execute_query({ "$or" => [{ memo: { "$search" => "a" } }, { amount_cents: 200 }] })

        expect(result.pluck(:id)).to match_array(ids_of(item_d))
      end

      it "searches a numeric operand as text" do
        order = create_mapped_item(amount_cents: 1, memo: "order 42", datetime: Date.new(2024, 4, 1))

        expect(search(42)).to match_array(ids_of(order))
      end

      it "rejects an operand that isn't a string or number" do
        expect { search(["alpha"]) }.to raise_error(Ledger::Query::Error, /\$search requires a string/)
      end

      it "works inside $or" do
        result = execute_query({ "$or" => [{ memo: { "$search" => "gamma" } }, { amount_cents: 200 }] })

        expect(result.pluck(:id)).to match_array(ids_of(item_d, item_f))
      end

      it "never matches another ledger's items" do
        other_item = create(:ledger_item, memo: "alpha payment")
        Ledger::Mapping.create(ledger: create(:event).ledger, ledger_item: other_item, on_primary_ledger: true)
        other_item.update_columns(ct_count: 1, memo: "alpha payment")

        expect(search("alpha payment")).to match_array(ids_of(item_b))
        result = execute_query({ "$or" => [{ memo: { "$search" => "pha yme" } }, { amount_cents: 200 }] })
        expect(result.pluck(:id)).to match_array(ids_of(item_b, item_d))
      end
    end
  end

  describe "logical operators" do
    context "$and" do
      it "combines conditions with AND" do
        result = execute_query({
                                 "$and" => [
                                   { amount_cents: { "$gt" => 100 } },
                                   { amount_cents: { "$lt" => 300 } }
                                 ]
                               })

        expect(result.to_sql).to match(/"amount_cents" > 100/)
        expect(result.to_sql).to match(/"amount_cents" < 300/)
        expect(result.pluck(:id)).to match_array(ids_of(item_c, item_d))
      end

      it "handles empty $and array" do
        result = execute_query({ "$and" => [] })

        expect { result.to_sql }.not_to raise_error
        # Empty $and should return all items (no filtering)
        expect(result.pluck(:id)).to match_array(ids_of(item_a, item_b, item_c, item_d, item_e, item_f, item_g))
      end
    end

    context "$or" do
      it "combines conditions with OR" do
        result = execute_query({
                                 "$or" => [
                                   { amount_cents: 0 },
                                   { amount_cents: 500 }
                                 ]
                               })

        expect(result.to_sql).to match(/OR/)
        expect(result.pluck(:id)).to match_array(ids_of(item_a, item_f))
      end

      it "handles empty $or array" do
        result = execute_query({ "$or" => [] })

        expect { result.to_sql }.not_to raise_error
        # Empty $or should return no items
        expect(result.pluck(:id)).to be_empty
      end
    end

    context "$nor" do
      it "negates a string condition" do
        result = execute_query({ "$nor" => [{ memo: "beta refund" }] })

        expect(result.to_sql).to match(/NOT/)
        # All items except item_d (which has memo "beta refund")
        expect(result.pluck(:id)).to match_array(ids_of(item_a, item_b, item_c, item_e, item_f, item_g))
      end

      it "negates the union of its conditions" do
        result = execute_query({ "$nor" => [{ amount_cents: 0 }, { amount_cents: 500 }] })

        # NOT (amount = 0 OR amount = 500): all items except item_a and item_f
        expect(result.pluck(:id)).to match_array(ids_of(item_b, item_c, item_d, item_e, item_g))
      end

      it "raises when given a hash instead of an array" do
        expect { execute_query({ "$nor" => { amount_cents: 100 } }) }.to raise_error(Ledger::Query::Error, /\$nor.*array/i)
      end
    end

    context "field-level $not" do
      it "negates an inner operator expression" do
        result = execute_query({ amount_cents: { "$not" => { "$gt" => 100 } } })

        # NOT (amount > 100): amount <= 100 → item_a, item_b, item_g
        expect(result.pluck(:id)).to match_array(ids_of(item_a, item_b, item_g))
      end

      it "matches NULL rows, mirroring MongoDB" do
        item_b.update_columns(linked_object_type: "Invoice")

        result = execute_query({ linked_object_type: { "$not" => { "$eq" => "Invoice" } } })

        # NOT (type = Invoice): every item except item_b, including the NULL-typed rows
        expect(result.pluck(:id)).to match_array(ids_of(item_a, item_c, item_d, item_e, item_f, item_g))
      end
    end

    context "top-level $not (removed in favor of $nor)" do
      it "is no longer a supported logical operator" do
        expect { execute_query({ "$not" => { amount_cents: 100 } }) }.to raise_error(Ledger::Query::Error, /Unsupported logical operator/)
      end
    end

    context "nesting" do
      it "$and containing $or" do
        # amount > 100 AND (memo = 'alpha refund' OR memo = 'beta payment')
        result = execute_query({
                                 "$and" => [
                                   { amount_cents: { "$gt" => 100 } },
                                   { "$or" => [
                                     { memo: "alpha refund" },
                                     { memo: "beta payment" }
                                   ]
}
                                 ]
                               })

        expect(result.to_sql).to match(/"amount_cents" > 100/)
        expect(result.to_sql).to match(/OR/)
        expect(result.pluck(:id)).to match_array(ids_of(item_c, item_e))
      end

      it "$and containing $or on the same column" do
        # amount < 300 AND (amount <= 0 OR amount >= 200)
        # Regression: Relation#merge replaces same-column conditions instead of
        # ANDing them, which silently dropped the outer amount condition.
        result = execute_query({
                                 "$and" => [
                                   { amount_cents: { "$lt" => 300 } },
                                   { "$or" => [
                                     { amount_cents: { "$lte" => 0 } },
                                     { amount_cents: { "$gte" => 200 } }
                                   ]
}
                                 ]
                               })

        expect(result.to_sql).to match(/"amount_cents" < 300/)
        expect(result.pluck(:id)).to match_array(ids_of(item_a, item_d))
      end

      it "$or containing $and" do
        # (amount >= 100 AND amount <= 100) OR (amount >= 300 AND amount <= 300)
        # Effectively: amount = 100 OR amount = 300
        result = execute_query({
                                 "$or" => [
                                   { "$and" => [
                                     { amount_cents: { "$gte" => 100 } },
                                     { amount_cents: { "$lte" => 100 } }
                                   ]
},
                                   { "$and" => [
                                     { amount_cents: { "$gte" => 300 } },
                                     { amount_cents: { "$lte" => 300 } }
                                   ]
}
                                 ]
                               })

        expect(result.to_sql).to match(/amount_cents.*AND.*amount_cents.*OR.*amount_cents.*AND.*amount_cents/)
        expect(result.pluck(:id)).to match_array(ids_of(item_b, item_e, item_g))
      end

      it "deeply nested query" do
        # (amount = 0) OR (amount > 100 AND memo = 'gamma payment')
        result = execute_query({
                                 "$or" => [
                                   { amount_cents: 0 },
                                   { "$and" => [
                                     { amount_cents: { "$gt" => 100 } },
                                     { memo: "gamma payment" }
                                   ]
}
                                 ]
                               })

        expect(result.to_sql).to match(/amount_cents.*OR.*amount_cents.*AND.*memo/)
        expect(result.pluck(:id)).to match_array(ids_of(item_a, item_f))
      end
    end
  end

  describe "error handling" do
    it "raises on unsupported logical operator" do
      query = { "$xor" => [{ amount_cents: 100 }] }
      expect { described_class.new(query).execute }.to raise_error(Ledger::Query::Error, /Unsupported logical operator/)
    end

    it "raises on unsupported comparison operator" do
      query = { amount_cents: { "$regex" => ".*" } }
      expect { described_class.new(query).execute }.to raise_error(Ledger::Query::Error, /Unsupported comparison operator/)
    end

    it "raises on non-hash query" do
      expect { described_class.new("invalid") }.to raise_error(Ledger::Query::Error, /must be a Hash/)
    end

    it "raises on invalid field name" do
      query = { invalid_column: 100 }
      expect { described_class.new(query).execute }.to raise_error(Ledger::Query::Error, /Invalid field name/)
    end

    it "raises when $and is given a hash instead of an array" do
      query = { "$and" => { amount_cents: { "$lte" => 100 } } }
      expect { described_class.new(query).execute }.to raise_error(Ledger::Query::Error, /\$and.*array/i)
    end

    it "raises when $or is given a hash instead of an array" do
      query = { "$or" => { amount_cents: 100 } }
      expect { described_class.new(query).execute }.to raise_error(Ledger::Query::Error, /\$or.*array/i)
    end

    it "raises on an array operand for $eq (use $in for membership)" do
      query = { amount_cents: { "$eq" => [100, 300] } }
      expect { described_class.new(query).execute }.to raise_error(Ledger::Query::Error, /array/i)
    end

    it "raises on an array operand for implicit equality" do
      query = { amount_cents: [100, 300] }
      expect { described_class.new(query).execute }.to raise_error(Ledger::Query::Error, /array/i)
    end

    it "raises with a clear message when $in is given a non-array operand" do
      query = { amount_cents: { "$in" => 5 } }
      expect { described_class.new(query).execute }.to raise_error(Ledger::Query::Error, /\$in.*array/i)
    end

    it "rejects a query nested beyond the depth limit" do
      query = { amount_cents: 1 }
      25.times { query = { "$and" => [query] } }

      expect { described_class.new(query) }.to raise_error(Ledger::Query::Error, /deep|nesting/i)
    end

    it "rejects a query with too many conditions" do
      query = { "$or" => Array.new(250) { |i| { amount_cents: i } } }

      expect { described_class.new(query) }.to raise_error(Ledger::Query::Error, /too many|conditions/i)
    end

    it "rejects an oversized array operand (e.g. a huge $in list)" do
      query = { amount_cents: { "$in" => (1..2000).to_a } }

      expect { described_class.new(query) }.to raise_error(Ledger::Query::Error, /array|too large|elements/i)
    end
  end

  describe "ledger scoping" do
    let_it_be(:other_event) { create(:event) }
    let(:other_ledger) { other_event.ledger }
    let(:other_item) { create_other_ledger_item(amount_cents: 100, memo: "other ledger item") }

    before { other_item }

    def create_other_ledger_item(**attrs)
      item = create(:ledger_item, **attrs)
      Ledger::Mapping.create(ledger: other_ledger, ledger_item: item, on_primary_ledger: true)
      item.update_columns(ct_count: 1, **attrs)
      item
    end

    it "scopes to single ledger when provided" do
      result = execute_query({ amount_cents: 100 })

      expect(result.to_sql).to match(/ledger_mappings/)
      expect(result.pluck(:id)).to match_array(ids_of(item_b, item_g))
      expect(result.pluck(:id)).not_to include(other_item.id)
    end

    it "scopes to multiple ledgers" do
      result = described_class.new({ amount_cents: 100 }).execute(ledgers: [test_ledger.id, other_ledger.id])

      expect(result.to_sql).to match(/ledger_mappings/)
      expect(result.to_sql).to match(/IN/)
      expect(result.pluck(:id)).to match_array(ids_of(item_b, item_g, other_item))
    end

    it "returns no items when ledgers is empty" do
      result = described_class.new({ amount_cents: 100 }).execute(ledgers: [])

      expect(result.pluck(:id)).to be_empty
    end

    it "queries across all ledgers only when all_ledgers is explicitly requested" do
      result = described_class.new({ amount_cents: 100 }).execute(all_ledgers: true)

      expect(result.to_sql).not_to match(/ledger_mappings/)
      expect(result.pluck(:id)).to include(item_b.id, item_g.id, other_item.id)
    end

    it "does not treat a truthy non-boolean all_ledgers as an opt-in to skip scoping" do
      result = described_class.new({ amount_cents: 100 }).execute(all_ledgers: "false")

      expect(result.to_sql).to match(/ledger_mappings/)
      expect(result.pluck(:id)).to be_empty
    end
  end

  describe "complex queries" do
    it "filters with multiple field conditions" do
      # amount > 0 AND memo contains 'payment' (using $in for specific values)
      result = execute_query({
                               "$and" => [
                                 { amount_cents: { "$gt" => 0 } },
                                 { memo: { "$in" => ["alpha payment", "beta payment", "gamma payment", "delta payment"] } }
                               ]
                             })

      expect(result.pluck(:id)).to match_array(ids_of(item_b, item_e, item_f, item_g))
    end

    it "combines $nor with $and" do
      # NOT(amount = 100) AND memo IS NOT NULL
      # Since all memos are non-null, this effectively just excludes items with amount_cents = 100
      result = execute_query({
                               "$and" => [
                                 { "$nor" => [{ amount_cents: 100 }] },
                                 { memo: { "$ne" => nil } }
                               ]
                             })

      # All items except item_b and item_g (which have amount_cents = 100)
      expect(result.pluck(:id)).to match_array(ids_of(item_a, item_c, item_d, item_e, item_f))
    end

    it "handles $or with $nor" do
      # amount = 0 OR NOT(memo = 'gamma payment')
      result = execute_query({
                               "$or" => [
                                 { amount_cents: 0 },
                                 { "$nor" => [{ memo: "gamma payment" }] }
                               ]
                             })

      # item_a (amount=0) + all items except item_f (gamma payment)
      expect(result.pluck(:id)).to match_array(ids_of(item_a, item_b, item_c, item_d, item_e, item_g))
    end
  end

  describe "virtual fields" do
    # Wiring up a category or a merchant touches the ledger item, and a
    # touched item refreshes itself from its (nonexistent) canonical
    # transactions — undoing what create_mapped_item pinned. Pin it back, so the
    # item still looks like a real transaction to the query.
    def repin(item, **attrs)
      item.update_columns(ct_count: 1, **attrs)
      item
    end

    context "tag" do
      let(:tag) { Tag.create!(event: test_event, label: "Travel", emoji: "✈️", color: "red") }

      before do
        Ledger::Item::Tag.create!(ledger_item: item_b, tag:)
      end

      it "matches only items tagged with it" do
        expect(execute_query({ tag: { "$eq" => tag.id } }).pluck(:id)).to match_array(ids_of(item_b))
      end

      it "matches nothing for a tag no item carries" do
        other_tag = Tag.create!(event: test_event, label: "Food", emoji: "🍕", color: "red")

        expect(execute_query({ tag: { "$eq" => other_tag.id } })).to be_empty
      end
    end

    context "category" do
      let(:category) { TransactionCategory.find_or_create_by!(slug: "benefits") }

      it "matches items whose canonical transaction carries the category" do
        ct = create(:canonical_transaction, ledger_item: item_c)
        TransactionCategoryMapping.create!(category:, categorizable: ct)
        repin(item_c)

        expect(execute_query({ category: { "$eq" => "benefits" } }).pluck(:id)).to match_array(ids_of(item_c))
      end

      it "matches items whose pending transaction carries the category" do
        cpt = create(:canonical_pending_transaction, ledger_item: item_d)
        TransactionCategoryMapping.create!(category:, categorizable: cpt)
        repin(item_d)

        expect(execute_query({ category: { "$eq" => "benefits" } }).pluck(:id)).to match_array(ids_of(item_d))
      end

      it "matches an item only once when both its settled and pending transactions carry the category" do
        # The two branches are UNION ALL'd, so this item's id is in the inner set
        # twice; IN must still yield one row.
        TransactionCategoryMapping.create!(category:, categorizable: create(:canonical_transaction, ledger_item: item_c))
        TransactionCategoryMapping.create!(category:, categorizable: create(:canonical_pending_transaction, ledger_item: item_c))
        repin(item_c)

        expect(execute_query({ category: { "$eq" => "benefits" } }).pluck(:id)).to eq(ids_of(item_c))
      end

      it "matches nothing for a slug that isn't a category" do
        expect(execute_query({ category: { "$eq" => "not-a-category" } })).to be_empty
      end
    end

    context "merchant" do
      it "matches only card charges at that merchant" do
        card_charge = CardCharge.create!(merchant_network_id: "MERCHANT-1")
        other_charge = CardCharge.create!(merchant_network_id: "MERCHANT-2")
        repin(item_e, linked_object_type: "CardCharge", linked_object_id: card_charge.id)
        repin(item_f, linked_object_type: "CardCharge", linked_object_id: other_charge.id)

        expect(execute_query({ merchant: { "$eq" => "MERCHANT-1" } }).pluck(:id)).to match_array(ids_of(item_e))
      end
    end

    it "narrows, rather than replaces, the rest of the query" do
      tag = Tag.create!(event: test_event, label: "Travel", emoji: "✈️", color: "red")
      { item_b => Date.new(2024, 1, 2), item_g => Date.new(2024, 3, 15) }.each do |item, datetime|
        Ledger::Item::Tag.create!(ledger_item: item, tag:)
        repin(item, datetime:)
      end

      result = execute_query({ "$and" => [{ tag: { "$eq" => tag.id } }, { datetime: { "$gte" => Date.new(2024, 3, 1) } }] })

      expect(result.pluck(:id)).to match_array(ids_of(item_g))
    end

    it "rejects operators other than $eq" do
      expect { execute_query({ tag: { "$gt" => 1 } }) }
        .to raise_error(Ledger::Query::Error, /Unsupported comparison operator for tag/)
    end

    it "raises a query error for a virtual field with no subquery behind it" do
      # Guards the parity between VIRTUAL_FIELDS and the case arms in
      # apply_virtual_predicate: adding a field to the constant without an arm
      # should raise, not return nil.
      stub_const("#{described_class}::VIRTUAL_FIELDS", described_class::VIRTUAL_FIELDS + ["nonexistent"])

      expect { execute_query({ nonexistent: { "$eq" => "x" } }) }
        .to raise_error(Ledger::Query::Error, /Unsupported virtual field: nonexistent/)
    end

    it "rejects array operands, so $eq never means IN" do
      %w[tag category merchant].each do |field|
        expect { execute_query({ field => { "$eq" => ["a", "b"] } }) }
          .to raise_error(Ledger::Query::Error, /does not support array operands/)
      end
    end
  end

  describe "empty items" do
    it "excludes items with no CTs and no CPTs" do
      empty_item = create_mapped_item(amount_cents: 100, memo: "empty item", datetime: Date.new(2024, 1, 4))
      empty_item.update_columns(ct_count: 0, cpt_count: 0)

      result = execute_query({ amount_cents: 100 })

      expect(result.pluck(:id)).to match_array(ids_of(item_b, item_g))
      expect(result.pluck(:id)).not_to include(empty_item.id)
    end

    it "includes items with a CT but no CPTs" do
      item_b.update_columns(ct_count: 1, cpt_count: 0)

      result = execute_query({ amount_cents: 100 })

      expect(result.pluck(:id)).to include(item_b.id)
    end

    it "includes items with a CPT but no CTs" do
      item_b.update_columns(ct_count: 0, cpt_count: 1)

      result = execute_query({ amount_cents: 100 })

      expect(result.pluck(:id)).to include(item_b.id)
    end
  end

  describe "preloading" do
    # Every page that renders a ledger reads these per row, so the query loads
    # them up front — otherwise a page's query count grows with its rows. Pages
    # needing more (the API serializer wants canonical transactions and receipts)
    # chain their own preloads on top.
    it "loads what the ledger row renders, so touching it costs no further queries" do
      # hcb_code is a has_one keyed on ledger_item_id, so point one at an item to
      # exercise the nested event preload rather than a set of nils.
      create(:hcb_code, ledger_item: item_c, event: test_event)

      items = execute_query({}).to_a

      queries = count_queries do
        items.each do |item|
          item.author
          item.linked_object
          item.tags.to_a
          item.hcb_code&.event
        end
      end

      expect(queries).to be_zero
    end

    it "costs nothing on a query that only aggregates" do
      # preload values don't fire until records are materialized, so callers
      # summing or counting don't pay for the row preloads.
      expect(count_queries { execute_query({}).sum(:amount_cents) }).to eq(1)
    end
  end

  describe "ordering" do
    # Items are born pending, so settle the whole set first — these tests are
    # about which items lead, and that only means something against a baseline
    # of settled ones.
    before { Ledger::Item.update_all(status: "settled") }

    # Every page that renders a ledger executes a query to get this ordering, so
    # it's the query's job rather than each page's.
    it "sorts pending items first, then newest first" do
      item_a.update_columns(status: "pending")
      item_e.update_columns(status: "pending")

      result = execute_query({})

      # item_e (Feb 15) and item_a (Jan 1) lead despite being older than
      # everything below them.
      expect(result.pluck(:id)).to eq(ids_of(item_e, item_a, item_g, item_f, item_d, item_c, item_b))
    end

    it "keeps pending items first once a narrowing predicate is applied" do
      item_b.update_columns(status: "pending")

      result = execute_query({ amount_cents: { "$lte" => 150 } })

      expect(result.pluck(:id)).to eq(ids_of(item_b, item_g, item_c, item_a))
    end
  end

  describe ".running_balance_cents" do
    before { Ledger::Item.update_all(status: "settled") }

    def running_balances(items, ledgers: [test_ledger])
      described_class.running_balance_cents(items:, ledgers:)
    end

    it "is the ledger's balance after each item, newest row equal to the ledger balance" do
      balances = running_balances([item_g, item_d, item_b])

      # Items accumulate oldest to newest: a(0) b(100) c(150) d(200) e(300) f(500) g(100)
      expect(balances).to eq(item_b.id => 100, item_d.id => 450, item_g.id => 1350)
      expect(balances[item_g.id]).to eq(test_ledger.balance_cents)
    end

    it "counts pending items last, so the newest pending row carries the ledger balance" do
      item_a.update_columns(status: "pending")
      item_e.update_columns(status: "pending")

      balances = running_balances([item_e, item_a, item_g])

      # Settled b..d, f, g sum to 1050; then the pending a, e land on top.
      expect(balances).to eq(item_g.id => 1050, item_a.id => 1050, item_e.id => 1350)
    end

    it "sums over the whole ledger, not just the items asked about" do
      page = execute_query({ memo: { "$search" => "refund" } })

      balances = running_balances(page)

      expect(page.pluck(:id)).to match_array(ids_of(item_c, item_d))
      expect(balances).to eq(item_c.id => 250, item_d.id => 450)
    end

    it "ignores items on other ledgers" do
      other = create(:event).ledger
      stray = create(:ledger_item, amount_cents: 9_999, datetime: Date.new(2024, 1, 1))
      Ledger::Mapping.create!(ledger: other, ledger_item: stray, on_primary_ledger: true)
      stray.update_columns(ct_count: 1, amount_cents: 9_999)

      expect(running_balances([item_g])).to eq(item_g.id => 1350)
      expect(running_balances([stray], ledgers: [other])).to eq(stray.id => 9_999)
    end

    it "is empty for no items without querying" do
      expect(count_queries { running_balances([]) }).to be_zero
    end
  end
end
