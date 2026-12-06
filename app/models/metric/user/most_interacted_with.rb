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
  module User
    class MostInteractedWith < Metric
      include Subject

      def calculate
        # Comments on transactions this user is behind, by others, and comments
        # this user left on others' transactions. A transaction's ledger item
        # knows who is behind it (its author), whatever kind of transaction it is.
        query = ActiveRecord::Base.sanitize_sql([<<~SQL, { user_id: user.id, year_start: Time.utc(Metric.year), year_end: Time.utc(Metric.year + 1) }])
          SELECT ledger_items.author_id AS user_1, comments.user_id AS user_2, COUNT(*)
          FROM comments
          JOIN hcb_codes ON comments.commentable_type = 'HcbCode' AND hcb_codes.id = comments.commentable_id
          JOIN ledger_items ON ledger_items.id = hcb_codes.ledger_item_id
          WHERE comments.created_at >= :year_start AND comments.created_at < :year_end
            AND ledger_items.author_id != comments.user_id
            AND (ledger_items.author_id = :user_id OR comments.user_id = :user_id)
            AND comments.user_id != 2891 -- This is the HCB user for automated comments
          GROUP BY ledger_items.author_id, comments.user_id
        SQL

        stats = ActiveRecord::Base.connection.execute(query).to_a.each_with_object({}) do |item, hash|
          other_user_id = item["user_2"] == user.id ? item["user_1"] : item["user_2"]
          hash[other_user_id] = (hash[other_user_id] || 0) + item["count"]
        end

        most_interacted_with = stats.max_by { |k, v| v }

        return nil if most_interacted_with.nil?

        most_interacted_with_user = ::User.find(most_interacted_with.first)

        { name: most_interacted_with_user.name, id: most_interacted_with_user.id, comments: most_interacted_with.last }
      end

      def metric
        # We're patching in user's profile picture here on demand (instead
        # storing it) so the link doesn't expire.

        user = ::User.find_by(id: super&.with_indifferent_access&.[](:id))
        image = ApplicationController.helpers.profile_picture_for(user)

        super&.merge({ "profile_picture" => image })
      end

    end
  end

end
