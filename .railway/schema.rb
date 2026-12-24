# frozen_string_literal: true

# Used only for db:prepare on an empty preview. Commit the schema once instead
# of waiting for Postgres to flush each table, index and foreign key separately.
# Rails still runs pending migrations and seeds outside this transaction.
ActiveRecord::Base.transaction do
  load Rails.root.join("db/schema.rb")
end
