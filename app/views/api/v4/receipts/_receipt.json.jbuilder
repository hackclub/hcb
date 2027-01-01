# frozen_string_literal: true

# locals: (json:, receipt:)

object_shape(json, receipt) do
  json.url receipt.url
  json.preview_url receipt.preview(only_path: false)
  json.filename receipt.file.blob.filename
  json.uploader do
    if receipt.user.present?
      json.partial! "api/v4/users/user", user: receipt.user
    else
      json.nil!
    end
  end

  suggested_transaction = @suggested_pairings&.dig(receipt.id)&.ledger_item&.hcb_code
  expand_association(json, :suggested_transaction, suggested_transaction, partial: "api/v4/transactions/transaction", as: :tx)
end
