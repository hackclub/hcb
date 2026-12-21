# frozen_string_literal: true

# == Schema Information
#
# Table name: legal_entity_payout_methods
#
#  id              :bigint           not null, primary key
#  archived        :boolean          default(FALSE), not null
#  default         :boolean          default(FALSE), not null
#  name            :string
#  created_at      :datetime         not null
#  updated_at      :datetime         not null
#  details_id      :bigint           not null
#  details_type    :string           not null
#  legal_entity_id :bigint           not null
#
# Indexes
#
#  index_le_payout_methods_one_default_per_entity        (legal_entity_id) UNIQUE WHERE ("default" = true)
#  index_legal_entity_payout_methods_on_details          (details_type,details_id) UNIQUE
#  index_legal_entity_payout_methods_on_legal_entity_id  (legal_entity_id)
#
class LegalEntity
  class PayoutMethod < ApplicationRecord
    has_paper_trail

    ALL_METHODS = [
      LegalEntity::PayoutMethod::AchTransfer,
      LegalEntity::PayoutMethod::Check,
      LegalEntity::PayoutMethod::Wire,
      LegalEntity::PayoutMethod::WiseTransfer,
    ].freeze
    UNSUPPORTED_METHODS = {
      # If a PayoutMethod is deprecated, add a key with the PayoutMethod's
      # class with the value being a hash with status_badge(string)
      # and reason(string)
    }.freeze

    # Lock payout method when in these states
    LOCKING_REPORT_STATES = %w[submitted reimbursement_requested reimbursement_approved].freeze

    self.table_name = "legal_entity_payout_methods"

    belongs_to :legal_entity
    belongs_to :details, polymorphic: true, dependent: :destroy, autosave: true
    has_many :reimbursement_reports, class_name: "Reimbursement::Report", foreign_key: :legal_entity_payout_method_id, inverse_of: :legal_entity_payout_method, dependent: :nullify
    has_many :locked_reimbursement_reports, -> { where(aasm_state: LOCKING_REPORT_STATES) }, class_name: "Reimbursement::Report", foreign_key: :legal_entity_payout_method_id, inverse_of: :legal_entity_payout_method

    before_save :unset_other_defaults, if: -> { default? && will_save_change_to_default? }

    scope :unarchived, -> { where(archived: false) }

    validates :name, length: { maximum: 100 }, allow_blank: true

    validate :details_must_be_supported

    after_save :refresh_pending_payments, if: -> { default? && saved_change_to_default? }

    # type-specific presentation lives on the detail record
    delegate :kind, :icon, :human_kind, :title_kind, :currency, :short_label, :detail_summary, :fee_reason, to: :details

    def display_name
      name.presence || title_kind
    end

    def self.details_class_for(type_name)
      ALL_METHODS.find { |klass| klass.name == type_name }
    end

    # Permits and returns the type-specific detail attributes for `type_name`
    # out of `params[:user][:payout_method_<kind>]`. Returns {} for an unknown
    # or missing type.
    def self.details_params_from(params, type_name)
      details_class = details_class_for(type_name)
      return {} unless details_class

      key = :"payout_method_#{details_class.name.demodulize.underscore}"
      params.require(:user).permit(key => details_class.permitted_attributes)[key] || {}
    end

    # Shared contract for `create_transfer(event, **attrs)` across every payout
    # method. Each detail class pulls only the attributes its transfer type
    # supports.
    #
    # Required (MUST be passed):
    #   amount:          Integer — amount in cents
    #   payment_for:     String  — description of the payment
    #   recipient_name:  String
    #   recipient_email: String
    #   user:            User    — the user initiating the transfer
    #   memo:            String  — required by Check and Wire; ignored by ACH and Wise
    #   purpose:         Symbol  - :payment or :reimbursement; required by Wire
    #
    # Optional (MAY be passed):
    #   send_email_notification:   Boolean — default false
    #   company_entry_description: String  — ACH only
    delegate :create_transfer, to: :details

    def self.unsupported?(details_class)
      UNSUPPORTED_METHODS.key?(details_class)
    end

    def self.unsupported_details(details_class)
      UNSUPPORTED_METHODS[details_class]
    end

    # A method is unsupported either because the whole method is deprecated, or
    # because it pays out over a rail (e.g. Interac) or currency (e.g. CNY) our processor has suspended.
    def unsupported?
      self.class.unsupported?(details.class) || details.try(:unsupported_recipient?) || false
    end

    def unsupported_details
      self.class.unsupported_details(details.class) ||
        (details.try(:unsupported_recipient?) ? { status_badge: "Unavailable", reason: details.unsupported_recipient_reason } : nil)
    end

    # Missing details the processor now requires (e.g. a Wise recipient's date of birth).
    def missing_required_fields
      details.try(:missing_required_fields) || []
    end

    # A method saved without its account details (e.g. a Wise method with no bank account) can't be completed
    # field by field: it has to be edited, since which fields it needs depends on what's picked in the form.
    def missing_account_details?
      details.try(:missing_account_details?) || false
    end

    def incomplete?
      missing_required_fields.any? || missing_account_details?
    end

    def missing_required_field_labels
      return [] unless incomplete?

      labels = details.required_field_definitions(missing_required_fields).map { |field| field[:label].downcase_first }
      labels.unshift("bank account details") if missing_account_details?
      labels
    end

    def incomplete_details
      return nil unless incomplete?

      reason =
        if missing_account_details?
          "Your payout method is missing its bank account details. Edit it to add them so payouts can be sent."
        else
          "Your payout method is missing the #{missing_required_field_labels.to_sentence}, which is now required to send payouts."
        end

      { status_badge: "Incomplete", reason: }
    end

    def ready_for_payout?
      !unsupported? && !incomplete?
    end

    def complete_details!(attrs)
      completing = missing_required_fields
      details.assign_attributes(attrs.slice(*completing))

      # Only the fields being completed can fail it. The form shows nothing else, and the method is often locked
      # by a report, so an older record breaking some other rule couldn't be fixed from there.
      details.validate(:complete_details)
      details.errors.attribute_names.reject { |attribute| attribute.to_s.in?(completing) }.each { |attribute| details.errors.delete(attribute) }
      raise ActiveRecord::RecordInvalid, details if details.errors.any?

      details.save!(validate: false)
      refresh_pending_payments if default?
    end

    def error_messages
      (errors.full_messages_for(:base) + (details&.errors&.full_messages || [])).uniq
    end

    def locked_by_processing_reimbursement_report?
      locked_reimbursement_reports.any?
    end

    def archive!
      update!(archived: true, default: false)
    end

    private

    # Unsupported rails are rejected by the detail record's own validation, which
    # keeps the message attached to the field the user picked.
    def details_must_be_supported
      if self.class.unsupported?(details.class)
        errors.add(:base, "#{self.class.unsupported_details(details.class)[:reason]} Please choose another method.")
      end
    end

    def refresh_pending_payments
      legal_entity.refresh_pending_contractors_payments!
    end

    def other_methods
      LegalEntity::PayoutMethod.where(legal_entity_id:).excluding(self)
    end

    def unset_other_defaults
      other_methods.update_all(default: false)
    end

  end

end
