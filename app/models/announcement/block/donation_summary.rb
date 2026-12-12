# frozen_string_literal: true

# == Schema Information
#
# Table name: announcement_blocks
#
#  id              :bigint           not null, primary key
#  deleted_at      :datetime
#  parameters      :jsonb
#  type            :string           not null
#  created_at      :datetime         not null
#  updated_at      :datetime         not null
#  announcement_id :bigint           not null
#
# Indexes
#
#  index_announcement_blocks_on_announcement_id  (announcement_id)
#  index_announcement_blocks_on_deleted_at       (deleted_at)
#
# Foreign Keys
#
#  fk_rails_...  (announcement_id => announcements.id)
#
class Announcement
  class Block
    class DonationSummary < ::Announcement::Block
      include HasEndDate

      # Before HasEndDate's validation, which runs after every before_validation
      before_validation :default_start_date

      delegate :empty?, to: :donations

      def custom_locals
        start_date = start_date_param
        end_date = end_date_param
        total = donations.sum(:amount)

        { donations:, total:, start_date:, end_date: }
      end

      private

      def donations
        start_date = start_date_param
        end_date = end_date_param

        @donations ||= announcement.event.donations.succeeded_and_not_refunded.where(created_at: start_date..end_date)
      end

      def start_date_param
        # Blocks saved before start dates were filled in can still have a blank one
        self.parameters["start_date"].present? ? DateTime.parse(self.parameters["start_date"]) : 1.month.ago
      end

      # A blank start would be stored and read later as a moving "a month ago"
      def default_start_date
        self.parameters ||= {}
        self.parameters["start_date"] = 1.month.ago.to_date.iso8601 if self.parameters["start_date"].blank?
      end

    end

  end

end
