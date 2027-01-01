# frozen_string_literal: true

# == Schema Information
#
# Table name: donation_fields
#
#  id         :bigint           not null, primary key
#  deleted_at :datetime
#  label      :string           not null
#  options    :jsonb            not null
#  required   :boolean          default(FALSE), not null
#  created_at :datetime         not null
#  updated_at :datetime         not null
#  event_id   :bigint           not null
#
# Indexes
#
#  index_donation_fields_on_event_id  (event_id)
#
# Foreign Keys
#
#  fk_rails_...  (event_id => events.id)
#
class Donation
  # A question an organization asks on its donation page, which a donor answers
  # by picking one of `options` (e.g. "Which school do you represent?").
  #
  # A donation keeps its own copy of the answers (see Donation::FieldResponses),
  # so renaming, editing or deleting a field never changes what past donors said.
  class Field < ApplicationRecord
    MAX_PER_EVENT = 5
    MAX_LABEL_LENGTH = 80
    MIN_OPTIONS = 2
    MAX_OPTIONS = 50
    MAX_OPTION_LENGTH = 100

    include Hashid::Rails
    hashid_config salt: ""

    belongs_to :event

    acts_as_paranoid

    normalizes :label, with: ->(label) { label.squish }
    # One of each option, ignoring case: two that differ only by case would be
    # the same choice to a donor.
    normalizes :options, with: ->(options) { Array.wrap(options).map { |option| option.to_s.squish }.compact_blank.uniq(&:downcase) }

    validates :label, presence: true, length: { maximum: MAX_LABEL_LENGTH }
    validate :label_is_unused
    validate :options_make_a_choice
    validate :maximum_fields_limit, on: :create

    private

    def other_fields
      return Donation::Field.none if event.nil?

      event.donation_fields.where.not(id:)
    end

    # Answers are exported in a column named after their field
    def label_is_unused
      return if label.blank?
      return unless other_fields.pluck(:label).any? { |other| other.casecmp?(label) }

      errors.add(:label, "is already used by another field")
    end

    def options_make_a_choice
      # `normalizes` leaves nil alone
      options = self.options || []

      if options.size < MIN_OPTIONS
        errors.add(:options, "must give donors at least #{MIN_OPTIONS} to choose from")
      elsif options.size > MAX_OPTIONS
        errors.add(:options, "can't be more than #{MAX_OPTIONS}")
      end

      if options.any? { |option| option.length > MAX_OPTION_LENGTH }
        errors.add(:options, "can't be longer than #{MAX_OPTION_LENGTH} characters each")
      end
    end

    def maximum_fields_limit
      return if other_fields.count < MAX_PER_EVENT

      errors.add(:base, "Organization can only have #{MAX_PER_EVENT} custom donation fields")
    end

  end

end
