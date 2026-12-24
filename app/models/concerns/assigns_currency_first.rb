# frozen_string_literal: true

# For models with an `amount` monetized `with_model_currency: :currency`.
# `amount=` converts to cents using the currency the record has at that moment,
# so `{ amount: "60000", currency: "JPY" }` would be read as USD and be 100 times
# too much. money-rails only corrects that once `amount` is next read, such as
# by validation. Assigning `currency` first makes the order of the hash irrelevant.
module AssignsCurrencyFirst
  extend ActiveSupport::Concern

  def assign_attributes(new_attributes)
    currency, others = new_attributes.to_h.partition { |name, _| name.to_s == "currency" }

    super((currency + others).to_h)
  end

  # Rails aliases this to its own `assign_attributes`, which would skip the one above.
  alias_method :attributes=, :assign_attributes
end
