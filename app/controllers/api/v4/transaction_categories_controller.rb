# frozen_string_literal: true

module Api
  module V4
    # The categories a transaction can have, so clients can show their labels
    # and know which ones a payment transfer accepts.
    class TransactionCategoriesController < ApplicationController
      # The list is the same for everyone.
      skip_verify_authorized only: [:index]

      def index
        @categories = TransactionCategory::Definition::ALL.values
        @payment_selectable = TransactionCategory::Definition.payment_selectable
      end

      # Clients need it to show transactions' categories and to choose a payment's.
      require_oauth2_scope "ledgers:read", :index

    end
  end
end
