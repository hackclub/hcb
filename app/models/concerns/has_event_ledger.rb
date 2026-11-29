# frozen_string_literal: true

module HasEventLedger
  extend ActiveSupport::Concern

  included do
    belongs_to :ledger, optional: true

    before_validation :assign_ledger, if: -> { new_record? || will_save_change_to_event_id? }
  end

  private

  def assign_ledger
    self.ledger = event&.ledger
  end

end
