# frozen_string_literal: true

module Api
  module V5
    module Transactions
      class Read
        def initialize(actor:, ledger:, &expand_organization)
          @organization = ledger.event
          @organizer_details = LedgerPolicy.new(actor, ledger).view_organizer_details?
          unless @organizer_details || EventPolicy.new(actor, @organization).public_transparency?
            raise ActiveRecord::RecordNotFound
          end

          @items = Ledger::ItemPolicy::Scope.new(actor, Ledger::Item.all).resolve_for(ledger)
          @expand_organization = expand_organization
        end

        def show(id)
          item = matching(@items, id).take!
          represent(item, organization_reference)
        end

        def index(after:, limit:)
          items = @items
          if after
            cursor = matching(items, after).take
            unless cursor
              raise ApplicationController::InvalidOperation, "after must identify a transaction in this collection"
            end

            items = items.where("(ledger_items.created_at, ledger_items.id) < (?, ?)", cursor.created_at, cursor.id)
          end

          reference = organization_reference
          page = items.order(created_at: :desc, id: :desc).limit(limit + 1).to_a
          { data: page.first(limit).map { |item| represent(item, reference) }, has_more: page.length > limit }
        end

        private

        def matching(items, id)
          items.where(id: Ledger::Item.where_public_id(id).select(:id))
        end

        def organization_reference
          expanded = @expand_organization.call
          expanded ? { organization: expanded } : { organization_id: @organization.public_id }
        end

        def represent(item, reference)
          fields = if @organizer_details
                     Representation.organizer_transaction(item)
                   else
                     Representation.public_transaction(item)
                   end

          fields.merge(reference)
        end

      end
    end
  end
end
