# frozen_string_literal: true

pagination_metadata(json)

json.data @payees, partial: "api/v4/payees/payee", as: :payee
