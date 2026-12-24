# frozen_string_literal: true

module Payroll
  class Position
    class ExpireNightlyJob < ApplicationJob
      queue_as :low

      def perform
        Payroll::Position.onboarded.where(end_date: ...Date.current).find_each(&:expire_later)
      end

    end

  end

end
