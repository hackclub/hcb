# frozen_string_literal: true

# "Grants / stipends" was renamed to "Grants" by adding a second category
# (#14208). Moves everything still under the old one: transactions, transfers,
# reimbursement expenses, and the categories a rejected repayment goes back to.
# Nothing can name it once it's gone from db/data/transaction_categories.json,
# since looking up its definition would raise.
class ConvertGrantsStipendsCategoryToGrants < ActiveRecord::Migration[8.1]
  def up
    # Few enough records in production that batching would be overkill.
    safety_assured do
      execute <<~SQL
        INSERT INTO transaction_categories (slug, created_at, updated_at)
        SELECT 'grants', NOW(), NOW() FROM transaction_categories WHERE slug = 'grants-stipends'
        ON CONFLICT (slug) DO NOTHING
      SQL

      [
        [:transaction_category_mappings, :transaction_category_id],
        [:disbursements, :source_transaction_category_id],
        [:disbursements, :destination_transaction_category_id]
      ].each do |table, column|
        execute <<~SQL
          UPDATE #{table}
          SET #{column} = (SELECT id FROM transaction_categories WHERE slug = 'grants')
          WHERE #{column} = (SELECT id FROM transaction_categories WHERE slug = 'grants-stipends')
        SQL
      end

      execute <<~SQL
        UPDATE reimbursement_expenses
        SET transaction_category_slug = 'grants'
        WHERE transaction_category_slug = 'grants-stipends'
      SQL

      execute <<~SQL
        UPDATE repayments
        SET previous_categories = REPLACE(previous_categories::text, '"grants-stipends"', '"grants"')::jsonb
        WHERE previous_categories::text LIKE '%"grants-stipends"%'
      SQL

      execute "DELETE FROM transaction_categories WHERE slug = 'grants-stipends'"
    end
  end

  def down
    # Irreversible: what used to be under "Grants / stipends" isn't recorded.
  end

end
