# frozen_string_literal: true

class Donation
  # What a donor picked for each of the organization's custom fields
  # (Donation::Field), on the two records the donation form creates: a one-time
  # Donation and a monthly RecurringDonation.
  #
  # The form hands over `field_answers`, the chosen option for each field's
  # hashid. Creating the record checks those against the organization's fields
  # and turns them into `field_responses`, which is what's stored:
  #
  #   [{ "field_id" => 1, "label" => "School", "value" => "Lincoln High" }]
  #
  # The label is stored with the answer so that a donation keeps saying what
  # its donor was asked, whatever the organization renames or deletes later.
  module FieldResponses
    extend ActiveSupport::Concern

    included do
      # Validations run before `before_create`, which is where both records
      # reach Stripe: a donor who skips a required field never gets that far.
      before_validation :build_field_responses, on: :create, if: :asked_custom_fields?
      validate :field_answers_fit_fields, on: :create, if: :asked_custom_fields?
    end

    def field_responses
      super || []
    end

    def field_answers
      @field_answers ||= {}
    end

    # @param answers [Hash] { field hashid => chosen option }, as the form sends it
    def field_answers=(answers)
      @field_answers = answers.is_a?(Hash) ? answers.to_h { |hashid, value| [hashid.to_s, value.to_s.strip] } : {}
    end

    # What the form gave for this field, right or wrong, so that the form can
    # show it again.
    def field_answer(field)
      field_answers[field.hashid].presence
    end

    private

    # Whether a donor was shown the organization's fields. Records that don't
    # come from the donation form answer no: requiring answers of them would
    # fail saves that have nobody to ask.
    def asked_custom_fields?
      true
    end

    def asked_fields
      event&.donation_fields.to_a
    end

    # Only the organization's own fields are read, and the label is theirs and
    # not the form's: anything else in `field_answers` is ignored.
    def build_field_responses
      self.field_responses = asked_fields.filter_map do |field|
        value = field_answer(field)
        next if value.nil?

        { "field_id" => field.id, "label" => field.label, "value" => value }
      end.presence
    end

    def field_answers_fit_fields
      asked_fields.each do |field|
        value = field_answer(field)

        if value.nil?
          errors.add(:base, "Please choose an option for “#{field.label}”") if field.required?
        elsif field.options.exclude?(value)
          errors.add(:base, "“#{value.truncate(Donation::Field::MAX_OPTION_LENGTH)}” isn't an option for “#{field.label}”")
        end
      end
    end

  end

end
