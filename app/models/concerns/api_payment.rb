# frozen_string_literal: true

# What every kind of payment shows the same way in the v5 API: one vocabulary of
# statuses, whatever the model's own states are called, and a time for each.
#
# A model defines `api_status` and the matching filter:
#
#   api_statuses "in_review" => -> { pending },
#                "canceled"  => -> { rejected.where.not(canceled_at: nil) }
#
# and, where the defaults below don't fit, `api_status_detail`, `api_approved_at`
# and the rest. A spec should hold the two against each other (see
# "an API payment" in spec/support/api/v5).
module ApiPayment
  extend ActiveSupport::Concern

  STATUSES = %w[in_review scheduled processing in_transit completed rejected canceled failed returned].freeze
  TERMINAL = %w[rejected canceled failed returned].freeze

  class_methods do
    def api_statuses(map = nil)
      return @api_statuses || superclass.api_statuses if map.nil?
      raise ArgumentError, "unknown statuses: #{(map.keys - STATUSES).to_sentence}" if (map.keys - STATUSES).any?

      @api_statuses = map.freeze
    end

    # Records with any of these statuses. A status this type never has matches nothing.
    def api_status_in(values)
      matches = api_statuses.values_at(*values).compact.map { |scope| unscoped.instance_exec(&scope).reorder(nil).select(:id).to_sql }
      return none if matches.empty?

      where("#{quoted_table_name}.id IN (#{matches.join(" UNION ")})")
    end
  end

  def api_status_detail = nil
  # Details an organization's public page shows too
  def api_public_status_details = []
  def api_public_status_detail = api_status_detail.presence_in(api_public_status_details)

  def api_canceled? = api_status == "canceled"
  def terminal? = TERMINAL.include?(api_status)

  # The model's own column of that name, when it has one. Both a rejection and a
  # cancellation end in the state "rejected", so each hides the other's time.
  def api_approved_at = try(:approved_at)
  def api_sent_at = try(:sent_at)
  def api_completed_at = try(:deposited_at)
  def api_rejected_at = (try(:rejected_at) if api_status == "rejected")
  def api_canceled_at = (try(:canceled_at) if api_canceled?)
  def api_failed_at = try(:failed_at)
  def api_returned_at = try(:returned_at)
end
