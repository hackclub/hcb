# frozen_string_literal: true

# locals: (json:, payout_method:, summary: true)

# Not an API object of its own: the details can hold full account numbers, so
# only what the web shows an organization's team gets out. Callers pass
# `summary: false` for a reader who can't see even that.
if payout_method.nil?
  json.payout_method nil
else
  json.payout_method do
    json.type payout_method.kind
    json.summary summary ? payout_method.detail_summary : nil
  end
end
