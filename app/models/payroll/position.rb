# frozen_string_literal: true

# == Schema Information
#
# Table name: payroll_positions
#
#  id                          :bigint           not null, primary key
#  aasm_state                  :string           not null
#  combine_contract_attachment :boolean          default(TRUE), not null
#  currency                    :string           default("USD"), not null
#  description                 :text             not null
#  end_date                    :date             not null
#  expired_at                  :datetime
#  onboarded_at                :datetime
#  onboarding_at               :datetime
#  rate_cents                  :integer          default(0), not null
#  rate_unit                   :string           default("hour"), not null
#  rejected_at                 :datetime
#  start_date                  :date             not null
#  terminated_at               :datetime
#  title                       :text             not null
#  created_at                  :datetime         not null
#  updated_at                  :datetime         not null
#  manager_id                  :bigint
#  payee_id                    :bigint           not null
#
# Indexes
#
#  index_payroll_positions_on_manager_id  (manager_id)
#  index_payroll_positions_on_payee_id    (payee_id)
#
# Foreign Keys
#
#  fk_rails_...  (payee_id => payees.id)
#
module Payroll
  class Position < ApplicationRecord
    include AASM
    include Contractable
    include HasPeriod
    include PgSearch::Model
    include Hashid::Rails
    include PublicActivity::Model

    has_paper_trail

    # Only create is tracked automatically. The other transitions are logged by
    # hand (see record_activity): most come from contract webhooks, jobs and
    # payee callbacks, where there's no controller to take an owner from.
    tracked owner: proc { |controller, record| controller&.current_user }, event_id: proc { |controller, record| record.event.id }, only: [:create]

    belongs_to :payee
    belongs_to :manager, optional: true, class_name: "User"

    delegate :display_name, to: :payee, prefix: true

    pg_search_scope :search_recipient, associated_against: { payee: [:display_name, :email] }, using: { tsearch: { prefix: true, dictionary: "english" } }
    # For viewers who can't see the payee's email (see `EventsController#contractors`).
    pg_search_scope :public_search_recipient, associated_against: { payee: [:display_name] }, using: { tsearch: { prefix: true, dictionary: "english" } }

    has_many :invoices, class_name: "Payroll::Invoice", foreign_key: "payroll_position_id", inverse_of: :payroll_position, dependent: :destroy
    has_many :payments, through: :invoices
    has_one :event, through: :payee
    has_one :legal_entity, through: :payee
    has_one :contract_event, through: :payee, source: :event # a requirement of Contractable
    has_one :contract, ->{ where.not(aasm_state: :voided) }, inverse_of: :contractable, as: :contractable

    has_one_attached :file
    validates :file, size: { less_than_or_equal_to: 25.megabytes }, content_type: [:pdf], if: -> { attachment_changes["file"].present? }

    monetize :rate_cents, with_model_currency: :currency

    FIXED_RATE_UNIT = "contract"

    normalizes :rate_unit, with: ->(unit) { unit&.strip&.downcase&.singularize }

    def fixed_rate?
      rate_unit == FIXED_RATE_UNIT
    end

    def rate_suffix
      case rate_unit
      when "hour" then "/hr"
      when FIXED_RATE_UNIT then " (fixed)"
      else " per #{rate_unit}"
      end
    end

    def rate_label
      "#{rate.format}#{rate_suffix}"
    end

    MAX_DURATION = 1.year
    MAX_START_LEAD_TIME = 6.months

    CONTRACTOR_ONBOARDING_STEPS = %i[tax_form contractor_signature payout_method].freeze

    ONBOARDING_REMINDER_DAYS = [1, 2, 7, 14].freeze
    ONBOARDING_REMINDER_INTERVAL_DAYS = 14

    EXPIRING_SOON_NOTICE = 7.days

    # After a position expires, the contractor may still submit one final
    # invoice (e.g. for their last stretch of work) within this window.
    FINAL_INVOICE_GRACE_PERIOD = 30.days

    after_create_commit do
      Payroll::Position::ExpireJob.set(wait_until: end_date.end_of_day).perform_later(self)
    end

    validates :title, :description, :start_date, :end_date, presence: true
    validates :rate_unit, presence: true, length: { maximum: 30 }
    validates :currency, inclusion: { in: Money::Currency.all.map(&:iso_code) }
    validate :end_date_after_start_date
    validate :start_date_within_set_lead_time
    validate :duration_within_set_max
    validate :manager_is_event_manager

    aasm timestamps: true do
      state :draft, initial: true
      state :under_review
      state :onboarding
      state :onboarded
      state :expired
      state :rejected
      state :terminated

      event :mark_under_review do
        transitions from: :draft, to: :under_review, if: -> { contract_signed_by?(:organizer) }
        transitions from: :onboarding, to: :under_review
      end

      event :mark_onboarding do
        transitions from: :under_review, to: :onboarding
      end

      event :mark_rejected do
        transitions from: [:under_review, :onboarding], to: :rejected

        after do
          record_activity(:rejected)
        end
      end

      event :mark_onboarded do
        transitions from: :onboarding, to: :onboarded, guard: :onboarding_complete?
        after do
          Payroll::PositionMailer.with(position: self).onboarded.deliver_later
          record_activity(:onboarded)
        end
      end

      event :mark_expired do
        transitions from: :onboarded, to: :expired

        after do
          Payroll::PositionMailer.with(position: self).ended.deliver_later
          record_activity(:expired)
        end
      end

      event :mark_terminated do
        transitions from: [:draft, :under_review, :onboarding, :onboarded], to: :terminated

        after do |terminated_by = nil|
          contract.mark_voided! if contract&.may_mark_voided?

          # If it's still under review or draft, we haven't sent any emails to the contractor yet,
          # so we won't tell them that they've been "terminated"
          Payroll::PositionMailer.with(position: self).terminated.deliver_later unless [:under_review, :draft].include?(aasm.from_state)

          # `from` lets the feed call ending a draft or under-review position a discard.
          record_activity(:terminated, owner: terminated_by, parameters: { from: aasm.from_state.to_s })
        end
      end
    end

    def status
      case aasm_state.to_sym
      when :onboarded
        :active
      when :under_review, :onboarding
        :onboarding
      when :expired
        :completed
      else
        aasm_state.to_sym
      end
    end

    def status_text
      status.to_s.humanize
    end

    def status_color
      case status
      when :active then "success"
      when :onboarding then "info"
      else "muted"
      end
    end

    # The steps a contractor must complete before payments can be sent, each as
    # { label:, complete: }. Rendered in the contractor show modal.
    def onboarding_checklist
      legal_entity = payee.legal_entity

      [
        {
          key: :organizer_signature,
          owner: :organizer,
          label: "Sign the contract",
          hint: "Starts the onboarding process",
          complete: contract_signed_by?(:organizer)
        },
        {
          key: :hcb_review,
          owner: :hcb,
          label: "HCB team review",
          hint: "The contractor is emailed once HCB signs",
          complete: contract_signed_by?(:hcb)
        },
        {
          key: :tax_form,
          owner: :contractor,
          label: "Submit tax information",
          hint: "Needed before contractor signs",
          complete: legal_entity&.completed_tax_form? || false
        },
        {
          key: :contractor_signature,
          owner: :contractor,
          label: "Contractor signs",
          hint: "Makes the agreement official",
          complete: contract_signed_by?(:contractor)
        },
        {
          key: :payout_method,
          owner: :contractor,
          label: "Add a payout method",
          hint: "Can be done at any time",
          complete: legal_entity&.default_payout_method_ready? || false
        },
      ]
    end

    # True once every onboarding step is done. Used both as the AASM guard for
    # +mark_onboarded+ and to decide whether to advance the position.
    def onboarding_complete?
      onboarding_checklist.all? { |step| step[:complete] }
    end

    # The next step the contractor still needs to complete, or nil once done.
    def next_onboarding_step
      onboarding_checklist.find { |step| !step[:complete] }
    end

    def contractor_onboarding_incomplete?
      onboarding_checklist.any? do |step|
        CONTRACTOR_ONBOARDING_STEPS.include?(step[:key]) && !step[:complete]
      end
    end

    # When the position expired, or when it's scheduled to (for positions that
    # haven't expired yet, or expired before +expired_at+ was recorded).
    def expiration_time
      expired_at || end_date.end_of_day
    end

    # The moment after which a final invoice can no longer be submitted.
    def final_invoice_deadline
      (expiration_time.to_date + FINAL_INVOICE_GRACE_PERIOD).end_of_day
    end

    # True while an expired position is within its grace period and the
    # contractor hasn't yet used it. A rejected final invoice doesn't count, so
    # the contractor can correct and resubmit it before the deadline.
    def final_invoice_window_open?
      expired? &&
        Time.current <= final_invoice_deadline &&
        !final_invoice_submitted?
    end

    def final_invoice_submitted?
      if invoices.loaded?
        invoices.any? { |invoice| invoice.persisted? && !invoice.rejected? && invoice.created_at > expiration_time }
      else
        invoices.where.not(aasm_state: :rejected).exists?(["created_at > ?", expiration_time])
      end
    end

    # Whether new invoices can be submitted against this position: while it's
    # active, or once more during the grace period after it ends.
    def accepting_invoices?
      onboarded? || final_invoice_window_open?
    end

    def onboarding_reminder_days
      days_remaining = (end_date - Date.current).to_i
      days = ONBOARDING_REMINDER_DAYS.dup
      days << days.last + ONBOARDING_REMINDER_INTERVAL_DAYS while days.last + ONBOARDING_REMINDER_INTERVAL_DAYS < days_remaining
      days.select { |day| day < days_remaining }
    end

    def refresh_onboarding_state!
      mark_onboarded! if onboarding? && may_mark_onboarded?
    end

    def on_contract_signed(contract)
      refresh_onboarding_state!
    end

    def on_contract_party_signed(party)
      refresh_onboarding_state!

      # HCB reviews only after organizer signs
      if party.organizer?
        mark_under_review!
      end

      # The contractor is only invited to sign once HCB has signed
      if party.hcb?
        # HCB signing is the "reviewed by HCB operations" step, so begin onboarding.
        mark_onboarding! if may_mark_onboarding?

        contractor = party.contract.party(:contractor)
        return if contractor.nil? || contractor.signed?

        notify_contractor_of_onboarding(contractor)
        schedule_onboarding_reminders
      end
    end

    def send_contract(organizer_user: nil, cosigner_email: nil, reissue_messages: {}, reissue_of: nil, **options)
      contract = nil
      organizer_user ||= reissue_of&.party(:organizer)&.user
      raise ArgumentError, "an organizer is required to send a payroll contract" if organizer_user.nil?

      ActiveRecord::Base.transaction do
        contract = Contract::PayrollPosition.create!(
          contractable: self,
          include_videos: false,
          external_template_id: Contract::PayrollPosition::DOCUSEAL_TEMPLATE_ID,
          prefills: {
            "payee_name"        => payee.display_name,
            "title"             => title,
            "description"       => description,
            "rate"              => rate_label,
            "start_date"        => start_date.to_fs(:long),
            "end_date"          => end_date.to_fs(:long),
            "documents"         => (file.attached? ? [{ "name" => file.blob.filename.to_s, "file" => Rails.application.routes.url_helpers.rails_blob_url(file) }] : nil),
            "combine_documents" => combine_contract_attachment
          }.compact,
          reissue_of:
        )
        contract.parties.create!(user: organizer_user, role: :organizer)
        contract.parties.create!(user: contractor_user, external_email: payee.email, role: :contractor)
      end

      begin
        contract.send!(reissue_messages:)
      rescue Faraday::Error
        # The contract row is already committed; void it (skipping the
        # on_contract_voided callback) so it doesn't linger as a broken,
        # un-sendable "pending" contract blocking future retries.
        contract.mark_voided!(reissuing: true) if contract.may_mark_voided?
        raise
      end

      contract
    end


    def on_contract_voided(contract)
      mark_rejected! if may_mark_rejected?
    end

    def contract_redirect_path
      Rails.application.routes.url_helpers.my_payroll_path
    end

    def contractable_link_label
      "contractor position"
    end

    def contractable_link_path
      Rails.application.routes.url_helpers.payroll_position_path(self)
    end

    # The contractor isn't emailed when the contract is sent; they're notified
    # only once HCB signs
    def contract_notify_when_sent
      false
    end

    # Contractor reminders are scheduled once HCB signs instead
    def contract_remind_when_reissued
      false
    end

    def contract_notify_hcb?
      false
    end

    def notify_mailer_for(party)
      return super unless party.contractor?

      Payroll::PositionMailer.with(position: self).onboarding.deliver_later
    end

    def notify_contractor_of_onboarding(contractor)
      contractor.notify
    rescue => e
      Rails.error.report(e, context: { payroll_position_id: id })
    end

    def contract_signed_by?(role)
      contract&.party(role)&.signed?
    end

    # Every org member sees these (and the org's Discord gets a copy), so the
    # partials show only the payee's name and the title, never the rate or email.
    # Reported rather than raised, so a logging failure never blocks a
    # termination or the expiry job.
    def record_activity(action, owner: nil, parameters: {})
      Rails.error.handle(context: { payroll_position_id: id }) do
        create_activity(key: "payroll_position.#{action}", owner:, event_id: event.id, parameters:)
      end
    end

    private

    def schedule_onboarding_reminders
      onboarding_reminder_days.each do |days|
        Payroll::Position::OnboardingReminderJob.set(wait: days.days).perform_later(self)
      end
    end

    def contractor_user
      User.find_by(email: payee.email)
    end

    def end_date_after_start_date
      return if start_date.blank? || end_date.blank?

      errors.add(:end_date, "must be after the start date") if end_date <= start_date
    end

    def start_date_within_set_lead_time
      return if start_date.blank?

      errors.add(:start_date, "cannot be more than 6 months in the future") if start_date > MAX_START_LEAD_TIME.from_now.to_date
    end

    def duration_within_set_max
      return if start_date.blank? || end_date.blank?

      errors.add(:end_date, "cannot be more than 1 year after the start date") if end_date > start_date + MAX_DURATION
    end

    def manager_is_event_manager
      return if manager.nil?

      op = event.organizer_positions.where(user_id: manager.id).last
      if op.nil? || op.role != "manager"
        errors.add(:manager, "must be a manager of the event this position is for")
      end
    end

  end
end
