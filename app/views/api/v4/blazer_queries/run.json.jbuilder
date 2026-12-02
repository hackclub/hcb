# frozen_string_literal: true

json.object "blazer_result"
json.query_id @query.id
json.columns @result.columns
json.rows @result.rows
json.cached_at @result.cached_at
