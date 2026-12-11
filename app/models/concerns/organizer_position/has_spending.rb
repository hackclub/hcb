# frozen_string_literal: true

class OrganizerPosition
  module HasSpending
    extend ActiveSupport::Concern
    included do
      has_many :spending_controls, class_name: "OrganizerPosition::Spending::Control"
      has_one :active_spending_control, -> { where(active: true) }, class_name: "OrganizerPosition::Spending::Control", inverse_of: :organizer_position

      after_save do
        spending_controls.find_by(active: true)&.deactivate if manager?
      end
    end
  end

end
