# frozen_string_literal: true

pagination_metadata(json)

json.data @payments, partial: "api/v4/payments/payment", as: :payment
