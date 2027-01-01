# frozen_string_literal: true

# == Schema Information
#
# Table name: tags
#
#  id         :bigint           not null, primary key
#  color      :text
#  emoji      :string           not null
#  label      :text
#  sort_index :integer
#  created_at :datetime         not null
#  updated_at :datetime         not null
#  event_id   :bigint           not null
#
# Indexes
#
#  index_tags_on_event_id  (event_id)
#
class Tag < ApplicationRecord
  include ActionView::Helpers::TextHelper # for `pluralize`

  include Hashid::Rails
  hashid_config salt: ""

  include PublicIdentifiable
  set_public_id_prefix :tag

  include ApiEventEmitting
  emits_api_events as: "tag", organization: :event, watch: %i[label color emoji sort_index]

  belongs_to :event
  # Legacy rows; tags now live on ledger items (see ledger_item_tags).
  # hcb_codes_tags has no foreign key, so without this a deleted tag orphans
  # them. delete_all, not destroy: HcbCodeTag's broadcast callbacks render
  # partials that now expect a ledger item.
  has_many :hcb_code_tags, dependent: :delete_all
  # Suggestions are no longer created, but hcb_code_tag_suggestions has a
  # foreign key to tags, so this stays until the table is dropped.
  has_many :hcb_code_tag_suggestions, dependent: :destroy, class_name: "HcbCode::Tag::Suggestion"
  has_many :hcb_codes, through: :hcb_code_tags
  has_many :ledger_item_tags, class_name: "Ledger::Item::Tag", dependent: :destroy
  has_many :ledger_items, through: :ledger_item_tags, class_name: "Ledger::Item"

  validates :label, presence: true, length: { maximum: 255 }, uniqueness: { scope: :event_id, case_sensitive: false }
  validate :only_one_valid_emoji

  COLORS = %w[muted red orange yellow green cyan blue purple].freeze
  validates :color, inclusion: { in: COLORS }

  include PgSearch::Model
  pg_search_scope :search_label, against: :label

  # Memoized: every row of a ledger page renders a delete button for each of the
  # event's tags, and they all share the same Tag records.
  def removal_confirmation_message(count: nil)
    @removal_confirmation_message ||= begin
      count ||= ledger_items.count
      removal = count.positive? ? ", and it will be removed from #{pluralize(count, 'transaction')}" : ""

      "Are you sure you'd like to delete this tag? This can't be undone#{removal}."
    end
  end

  # Moves the tag to a place in its organization's list, and numbers the others
  # around it. False when there's no such place.
  def move_to(position)
    tags = event.tags.to_a
    return false unless position.between?(0, tags.size - 1)

    tags.delete(self)
    tags.insert(position, self)
    transaction { tags.each_with_index { |tag, index| tag.update!(sort_index: index) } }
    true
  end

  private

  def only_one_valid_emoji
    if !emoji.present? || (emoji.grapheme_clusters.size > 1 || !emoji.match?(/\A(\p{Emoji})/))
      errors.add(:emoji, "must be a single emoji")
    end
  end

end
