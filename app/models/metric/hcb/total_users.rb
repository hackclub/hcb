# frozen_string_literal: true

# == Schema Information
#
# Table name: metrics
#
#  id            :bigint           not null, primary key
#  aasm_state    :string           not null
#  canceled_at   :datetime
#  completed_at  :datetime
#  failed_at     :datetime
#  metric        :jsonb
#  processing_at :datetime
#  type          :string           not null
#  year          :integer
#  created_at    :datetime         not null
#  updated_at    :datetime         not null
#  subject_id    :bigint
#  subject_type  :string
#
# Indexes
#
#  index_metrics_on_subject                                        (subject_type,subject_id)
#  index_metrics_on_subject_type_and_subject_id_and_type_and_year  (subject_type,subject_id,type,year) UNIQUE
#
class Metric
  module Hcb
    class TotalUsers < Metric
      include AppWide

      # Payroll positions that got past a manager's draft and review: the
      # contractor was hired, whether or not they're still working.
      HIRED_POSITION_STATES = %w[onboarding onboarded expired terminated].freeze

      def calculate
        self.class.counted_users.count
      end

      # Everyone who has done something on HCB: joined an organization's team,
      # received a card grant, filed a reimbursement report, submitted an
      # application for an organization, or was hired as a contractor.
      # Accounts that never got past signing up aren't counted.
      def self.counted_users
        users = ::User.all

        users.where(id: ::OrganizerPosition.select(:user_id))
             .or(users.where(id: ::CardGrant.select(:user_id)))
             .or(users.where(id: ::Reimbursement::Report.select(:user_id)))
             .or(users.where(id: ::Event::Application.where.not(submitted_at: nil).select(:user_id)))
             .or(users.where(id: contractors.select(:user_id)))
             .or(users.where(id: ::Employee.where(entity_type: "User").select(:entity_id)))
      end

      # People hired through HCB Payroll. A position belongs to a payee, which
      # belongs to a legal entity (a person or their company) that users act for.
      def self.contractors
        hired_payees = ::Payee.where(id: ::Payroll::Position.where(aasm_state: HIRED_POSITION_STATES).select(:payee_id))

        ::LegalEntityUser.where(legal_entity_id: hired_payees.select(:legal_entity_id))
      end

    end
  end

end
