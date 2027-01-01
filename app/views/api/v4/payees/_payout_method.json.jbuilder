# frozen_string_literal: true

# locals: (json:, payout_method:)

# Not an API object of its own: the details can hold full account numbers, so
# only what the web shows an organization's team gets out.
if payout_method.nil?
  json.payout_method nil
else
  json.payout_method do
    json.type payout_method.kind
    json.summary payout_method.detail_summary
  end
end
