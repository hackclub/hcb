# frozen_string_literal: true

json.data @disbursements, partial: "api/v4/transactions/disbursement", as: :disbursement
