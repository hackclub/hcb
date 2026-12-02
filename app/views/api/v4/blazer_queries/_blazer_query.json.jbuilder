# frozen_string_literal: true

# locals: (json:, blazer_query:)

# Blazer queries are Blazer gem records, not PublicIdentifiable models, so they
# skip object_shape and use the same integer ID as the Blazer UI's URLs.
json.id blazer_query.id
json.object "blazer_query"
json.name blazer_query.name
json.statement blazer_query.statement
json.variables blazer_query.variables
json.created_at blazer_query.created_at
