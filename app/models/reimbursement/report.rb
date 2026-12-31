# frozen_string_literal: true

# == Schema Information
#
# Table name: reimbursement_reports
#
#  id                            :bigint           not null, primary key
#  aasm_state                    :string           not null
#  conversion_rate               :float            default(1.0), not null
#  currency                      :string           default("USD"), not null
#  deleted_at                    :datetime
#  expense_number                :integer          default(0), not null
#  invite_message                :text
#  maximum_amount_cents          :integer
#  name                          :text
#  reimbursed_at                 :datetime
#  reimbursement_approved_at     :datetime
#  reimbursement_requested_at    :datetime
#  rejected_at                   :datetime
#  submitted_at                  :datetime
#  created_at                    :datetime         not null
#  updated_at                    :datetime         not null
#  card_grant_id                 :bigint
#  event_id                      :bigint
#  invited_by_id                 :bigint
#  legal_entity_payout_method_id :bigint
#  reviewer_id                   :bigint
#  user_id                       :bigint           not null
#
# Indexes
#
#  index_reimbursement_reports_on_card_grant_id                  (card_grant_id)
#  index_reimbursement_reports_on_event_id                       (event_id)
#  index_reimbursement_reports_on_invited_by_id                  (invited_by_id)
#  index_reimbursement_reports_on_legal_entity_payout_method_id  (legal_entity_payout_method_id)
#  index_reimbursement_reports_on_reviewer_id                    (reviewer_id)
#  index_reimbursement_reports_on_updated_at                     (updated_at)
#  index_reimbursement_reports_on_user_id                        (user_id)
#
# Foreign Keys
#
#  fk_rails_...  (event_id => events.id)
#  fk_rails_...  (invited_by_id => users.id)
#  fk_rails_...  (legal_entity_payout_method_id => legal_entity_payout_methods.id) ON DELETE => nullify
#  fk_rails_...  (user_id => users.id)
#
module Reimbursement
  class Report < ApplicationRecord
    include ::Shared::AmpleBalance

    include Hashid::Rails
    hashid_config salt: ""

    include PublicIdentifiable
    set_public_id_prefix :rmr

    belongs_to :user

    belongs_to :event, optional: true

    validate do
      unless draft? || event.present?
        errors.add(:base, "non-draft reports must belong to an event")
      end
    end

    validate :cannot_change_event_when_card_grant_present, on: :update
    validate :reviewer_must_be_eligible, if: -> { reviewer_id_changed? && reviewer.present? }

    before_validation(if: -> { event_id_changed? && !reviewer_id_changed? && reviewer.present? }) { self.reviewer = nil }

    validates :name, no_urls: true, if: ->(report){ report.from_public_reimbursement_form? }
    normalizes :name, with: ->(name) { name&.strip }

    belongs_to :inviter, class_name: "User", foreign_key: "invited_by_id", optional: true, inverse_of: :created_reimbursement_reports
    belongs_to :reviewer, class_name: "User", optional: true, inverse_of: :assigned_reimbursement_reports
    belongs_to :card_grant, optional: true
    belongs_to :legal_entity_payout_method, class_name: "LegalEntity::PayoutMethod", optional: true

    has_paper_trail ignore: :expense_number
    include HasPaperTrailHelpers

    monetize :maximum_amount_cents, allow_nil: true
    monetize :amount_to_reimburse_cents, allow_nil: true, with_model_currency: :currency
    monetize :amount_cents, as: "amount", allow_nil: true, with_model_currency: :currency
    validates :maximum_amount_cents, numericality: { greater_than: 0 }, allow_nil: true, integer_column: true
    has_many :expenses, foreign_key: "reimbursement_report_id", inverse_of: :report, dependent: :destroy
    has_one :payout_holding, inverse_of: :report
    alias_attribute :report_name, :name

    alias payout_method legal_entity_payout_method

    attribute :name, :string, default: -> { "Expenses from #{Time.now.strftime("%B %e, %Y")}" }

    scope :search, ->(q) { joins("LEFT JOIN users AS u2 on u2.id = reimbursement_reports.user_id").where("u2.full_name ILIKE :query OR u2.email ILIKE :query OR reimbursement_reports.name ILIKE :query", query: "%#{User.sanitize_sql_like(q)}%") }
    PENDING_STATES = %w[draft submitted reimbursement_requested].freeze

    scope :pending, -> { where(aasm_state: PENDING_STATES) }
    scope :to_calculate_total, -> { where.not(aasm_state: ["rejected"]) }
    scope :visible, -> { joins(:user).where.not(user: { full_name: nil }, invited_by_id: nil) }
    # view https://github.com/hackclub/hcb/issues/8486 for context behind this scope

    # Reports waiting on `user`'s review: assigned to them, or unassigned in an
    # organization whose reports they review. Managers can't approve their own
    # reports, so those are left out.
    scope :assigned_to_review, ->(user) { submitted.where(reviewer: user).where.not(user:) }
    scope :unassigned_to_review, ->(user) do
      reviewing_events = Event::ReimbursementReviewer::OptIn.joins(:organizer_position).where(organizer_positions: { user_id: user.id }).select(:event_id)
      submitted.where(event_id: reviewing_events, reviewer_id: nil).where.not(user:)
    end
    scope :to_review, ->(user) { assigned_to_review(user).or(unassigned_to_review(user)) }

    include AASM
    include Commentable

    include PublicActivity::Model
    tracked owner: proc{ |controller, record| controller&.current_user }, recipient: proc { |controller, record| record.user }, event_id: proc { |controller, record| record.event&.id }, only: [:create]

    include TouchHistory

    broadcasts_refreshes_to ->(report) { report.was_touched? ? :_noop : report }

    acts_as_paranoid

    before_create :set_payout_method

    after_create_commit do
      # Eventless draft reports (created via Discord, SMS, or email) have nobody
      # to invite on behalf of; the invitation email is entirely event-scoped.
      ReimbursementMailer.with(report: self).invitation.deliver_later if inviter != user && event.present?
      Reimbursement::OneDayReminderJob.set(wait: 1.day).perform_later(self)
      Reimbursement::SevenDaysReminderJob.set(wait: 7.days).perform_later(self)
    end

    after_commit :invalidate_cached_data # do this after commit for expense touch-ing

    aasm timestamps: true do
      state :draft, initial: true
      state :submitted
      state :reimbursement_requested
      state :reimbursement_approved
      state :reimbursed
      state :rejected
      state :reversed

      event :mark_submitted do
        transitions from: [:draft, :reimbursement_requested], to: :submitted do
          guard do
            payout_method.present? && !user.onboarding? && event && !exceeds_maximum_amount? && !below_minimum_amount? &&
              expenses.any? && !missing_receipts? && !missing_categories? && !event.financially_frozen? && expenses.none? { |e| e.amount.zero? } &&
              !mismatched_currency? && payout_method_allowed?
          end
        end
        after do
          if team_review_required?
            ReimbursementMailer.with(report: self).review_requested.deliver_later
            create_activity(key: "reimbursement_report.review_requested", owner: user, recipient: reviewer.presence || event, event_id: event.id)
          else
            create_activity(key: "reimbursement_report.submitted", owner: user, recipient: event, event_id: event.id)
            expenses.pending.each do |expense|
              expense.mark_approved!
            end
            self.mark_reimbursement_requested!
          end
        end
      end

      event :mark_reimbursement_requested do
        transitions from: :submitted, to: :reimbursement_requested do
          guard do
            expenses.approved.exists? && amount_to_reimburse > 0 && (!maximum_amount_cents || currency != "USD" || expenses.approved.sum(:amount_cents) <= maximum_amount_cents) && event && (currency != "USD" || Shared::AmpleBalance.ample_balance?(amount_to_reimburse_cents, event)) && !event.financially_frozen?
          end
        end
        after do
          # Reimbursement::NightlyJob.perform_later
        end
      end

      event :mark_reimbursement_approved do
        transitions from: :reimbursement_requested, to: :reimbursement_approved do
          guard do
            expenses.approved.exists? && amount_to_reimburse > 0 && (!maximum_amount_cents || currency != "USD" || expenses.approved.sum(:amount_cents) <= maximum_amount_cents) && event && (currency != "USD" || Shared::AmpleBalance.ample_balance?(expenses.approved.sum(:amount_cents), event)) && !event.financially_frozen? &&
              !payout_method_incomplete?
          end
        end
        after do |options = {}|
          # Fetched first so a missing approver fails before anything is sent.
          approved_by = options.fetch(:approved_by)
          ReimbursementMailer.with(report: self).reimbursement_approved.deliver_later
          create_activity(key: "reimbursement_report.approved", owner: approved_by, recipient: user, event_id: event&.id)
          reimburse!
        end
      end

      event :mark_rejected do
        transitions from: [:draft, :submitted, :reimbursement_requested], to: :rejected
        # AASM passes event arguments as one positional hash, which a block won't
        # unpack into keyword arguments, so read them from `options` instead.
        after do |options = {}|
          track_activity = options.fetch(:track_activity, true)
          rejected_by = options.fetch(:rejected_by) if track_activity
          ReimbursementMailer.with(report: self).rejected.deliver_later unless options[:skip_mailer]
          create_activity(key: "reimbursement_report.rejected", owner: rejected_by, recipient: user, event_id: event&.id) if track_activity
        end
      end

      event :mark_draft do
        transitions from: [:submitted, :reimbursement_requested, :rejected], to: :draft
        after do
          # Once a report becomes unlocked, any changes would render existing fees outdated
          expenses.where(type: Reimbursement::Expense::Fee.name).destroy_all
        end
      end

      event :mark_reimbursed do
        transitions from: :reimbursement_approved, to: :reimbursed
      end

      event :mark_reversed do
        transitions from: :reimbursed, to: :reversed
        # Credited to whoever reversed it (today, an admin clicking "Reverse"),
        # falling back to HCB. Read from `options`, as in `mark_rejected`.
        after do |options = {}|
          reversed_by = options[:reversed_by] || User.system_user
          create_activity(key: "reimbursement_report.reversed", owner: reversed_by, recipient: user, event_id: event&.id)
        end
      end
    end

    def status_text
      return "Review Requested" if submitted?
      return "Processing" if reimbursement_requested?
      return "⚠️ Processing" if reimbursed? && payout_holding&.failed?
      return "In Transit" if reimbursement_approved?
      return "In Transit" if reimbursed? && !payout_holding.sent?
      return "Canceled" if reversed?

      aasm_state.humanize.titleize
    end

    def admin_status_text
      return "HCB Review Requested" if reimbursement_requested?
      return "Organizers Reviewing" if submitted?

      status_text
    end

    def status_color
      return "muted" if draft?
      return "info" if submitted?
      return "error" if rejected?
      return "purple" if reimbursement_requested?
      return "warning" if reimbursed? && payout_holding&.failed? || reversed?
      return "success" if reimbursement_approved? || reimbursed?

      return "primary"
    end

    # Who has to act next for a pending report to move forward: the person who
    # filed it (draft), the organization (submitted), or HCB (reimbursement requested).
    def waiting_on
      return :submitter if draft?
      return :organization if submitted?
      return :hcb if reimbursement_requested?

      nil
    end

    # Names whoever #waiting_on points at, as `viewer` would refer to them.
    # An assigned reviewer stands in for the organization. `within_organization`
    # is for pages that are already about the report's organization, where
    # repeating its name says nothing.
    def waiting_on_name(viewer: nil, within_organization: false)
      case waiting_on
      when :submitter
        viewer.present? && viewer == user ? "you" : user.first_name.presence || "the submitter"
      when :organization
        if reviewer.present?
          viewer == reviewer ? "you" : reviewer.first_name.presence || reviewer.name
        elsif within_organization
          "your team"
        else
          event&.name || "the organization"
        end
      when :hcb
        "HCB"
      end
    end

    def waiting_on_text(**)
      "Waiting on #{waiting_on_name(**)}" if waiting_on
    end

    # The hands a report passes through, in order. The organization only gets a
    # turn when it has to review the report (see the `mark_submitted` event).
    def waiting_on_steps
      [:submitter, (:organization if submitted? || team_review_required?), :hcb].compact
    end

    def initiated_transfer_text
      if payout_holding&.payout_transfer.is_a?(IncreaseCheck)
        return "mailed"
      end

      return "initiated"
    end

    def transfer_text
      case payout_holding&.payout_transfer
      when AchTransfer
        return "ACH transfer"
      when PaypalTransfer
        return "PayPal transfer"
      when IncreaseCheck
        return "check"
      when WiseTransfer
        return "Wise transfer"
      when Wire
        return "international wire"
      end

      return "transfer"
    end

    # In-flight reports are held only for incomplete methods: unlike unsupported ones, the user can fix them while locked.
    def payout_method_incomplete?
      payout_method.present? && payout_method.incomplete?
    end

    def incomplete_payout_method_message
      "#{user.name} needs to add the #{payout_method.missing_required_field_labels.to_sentence} to their payout method before this report can be paid."
    end

    def locked?
      !draft?
    end

    def can_change_payout_method?
      draft?
    end

    def closed?
      reimbursement_approved? || reimbursed? || rejected? || reversed?
    end

    # Keep in sync with Report.amount_cents_by_id, which computes this for many reports at once.
    def amount_cents
      return amount_to_reimburse_cents if reimbursement_requested? || reimbursement_approved? || reimbursed?

      expenses.to_sum.sum(:amount_cents)
    end

    # Batch version of #amount_cents (keep in sync). Returns { report_id => cents }.
    def self.amount_cents_by_id(reports)
      sums = Reimbursement::Expense.to_sum.where(reimbursement_report_id: reports.select(:id)).group(:reimbursement_report_id, :aasm_state).sum(:amount_cents)
      totals = Hash.new(0)
      sums.each { |(id, _), cents| totals[id] += cents }

      reports.pluck(:id, :aasm_state, :maximum_amount_cents, :currency).to_h do |id, aasm_state, maximum_amount_cents, currency|
        approved = sums.fetch([id, "approved"], 0)

        amount = if aasm_state.in?(%w[reimbursement_requested reimbursement_approved reimbursed])
                   maximum_amount_cents && currency == "USD" ? [approved, maximum_amount_cents].min : approved
                 else
                   totals[id]
                 end

        [id, amount]
      end
    end

    def amount_to_reimburse_cents
      return [expenses.approved.to_sum.sum(:amount_cents), maximum_amount_cents].min if maximum_amount_cents && currency == "USD"

      expenses.approved.to_sum.sum(:amount_cents)
    end

    def fees_charged_cents
      expenses.approved.where(type: Reimbursement::Expense::Fee.name).sum(:amount_cents)
    end

    def comment_recipients_for(comment)
      users = []
      users += self.comments.map(&:user)
      users += self.comments.flat_map(&:mentioned_users)
      users << self.user
      users += User.where(id: self.versions.pluck(:whodunnit))

      if comment.admin_only?
        users << self.event.point_of_contact if self.event
        return users.uniq.select(&:auditor?).reject(&:no_threads?).excluding(comment.user).collect(&:email_address_with_name)
      end

      users.uniq.excluding(comment.user).reject(&:no_threads?).collect(&:email_address_with_name)
    end

    def comment_mentionable(current_user: nil)
      users = []
      users += self.comments.includes(user: { profile_picture_attachment: :blob }).map(&:user)
      users += self.comments.flat_map(&:mentioned_users)
      users += self.event.users.includes(profile_picture_attachment: :blob) if self.event
      users << self.user

      users.uniq
    end

    def comment_mailer_subject
      return "New comment on #{self.name}."
    end

    # The expenses as the report's page lists them, with what each card renders already loaded.
    def expenses_for_display
      @expenses_for_display ||= Reimbursement::Expense.preload_receipts_for_display(
        expenses.order(created_at: :asc).includes(:approved_by, :event).to_a
      )
    end

    def initial_draft?
      draft? && submitted_at.nil?
    end

    # Reports can be eventless while they're drafts (e.g. created via Discord,
    # SMS, or email); the event-dependent helpers below must tolerate that.
    def team_review_required?
      return false if event.nil?

      user.admin? || !Authz.for(user).allowed_to?(:review_report?, self) || (event.reimbursements_require_organizer_peer_review && event.eligible_reimbursement_reviewers.where.not(id: user_id).exists?)
    end

    def reviewer_selectable?
      event.present? && card_grant.blank? && !event.reviewer_selection_disabled?
    end

    def reviewer_assignable_by_creator?
      event.present? && card_grant.present? && !event.reviewer_selection_disabled?
    end

    def assigned_reviewer_required?
      event.present? && event.reviewer_selection_required?
    end

    def eligible_reviewers
      return User.none if event.nil?

      event.eligible_reimbursement_reviewers
    end

    def reimbursement_confirmation_message
      return nil if expenses.pending.none?

      "#{expenses.pending.count} #{"expense".pluralize(expenses.pending.count)} #{expenses.pending.count == 1 ? "hasn't" : "haven't"} been approved; if you continue, #{expenses.pending.count == 1 ? "it" : "these"} will not be reimbursed."
    end

    def missing_receipts?
      expenses.complete.with_receipt.count != expenses.count
    end

    def expenses_missing_category
      # Fees are always bank fees (Reimbursement::Expense::Fee overrides the
      # slug in Ruby), so the column alone can't tell them apart from uncategorized expenses.
      expenses.where.not(type: Reimbursement::Expense::Fee.name).where(transaction_category_slug: nil)
    end

    def missing_categories?
      expenses_missing_category.exists?
    end

    def mismatched_currency?
      payout_method.present? && currency != payout_method.currency
    end

    # An unsupported payout method (e.g. a disabled Wise currency) only blocks new
    # submissions; reports already in flight can still be paid out.
    def unsupported_payout_method?
      draft? && payout_method.present? && payout_method.unsupported?
    end

    def convert_report_currency!(new_currency)
      old_currency = currency

      ActiveRecord::Base.transaction do
        update!(currency: new_currency)

        expenses.each do |expense|
          fractional = Money.from_amount(expense.value, old_currency).cents
          full = Money.from_cents(fractional, new_currency).amount

          expense.update!(value: full)
        end
      end
    end

    def exceeds_maximum_amount?
      maximum_amount_cents && amount_cents > maximum_amount_cents && currency == "USD"
    end

    delegate :minimum_wire_amount_cents, to: :event, allow_nil: true

    def below_minimum_amount?
      payout_method&.details.is_a?(LegalEntity::PayoutMethod::Wire) && minimum_wire_amount_cents.present? && amount_cents < minimum_wire_amount_cents
    end

    def from_public_reimbursement_form?
      invited_by_id.nil?
    end

    def wise_transfer_quote_amount
      @wise_transfer_quote_amount ||= WiseTransfer.generate_quote(amount)
    rescue
      Money.from_cents(0)
    end

    def cached_wise_transfer_quote_amount
      Rails.cache.fetch("cached_wise_transfer_quote_amount_#{id}", expires_in: 12.hours, skip_nil: true) do
        WiseTransfer.generate_quote(amount)
      rescue
        nil
      end || Money.from_cents(0)
    end

    def wise_transfer_quote_without_fees_amount
      @wise_transfer_quote_without_fees_amount ||= WiseTransfer.generate_detailed_quote(amount)[:without_fees_usd_amount]
    rescue
      Money.from_cents(0)
    end

    def wise_transfer_may_exceed_balance?
      return false if event.nil?

      !::Shared::AmpleBalance.ample_balance?(cached_wise_transfer_quote_amount.cents, event)
    end

    def convert_to_wise_transfer!(as: User.system_user)
      raise "Can only convert reports in 'Reimbursement Requested' state" unless reimbursement_requested?
      raise incomplete_payout_method_message if payout_method_incomplete?

      payout_method = self.payout_method&.details

      account_holder =
        if payout_method.respond_to?(:account_holder)
          payout_method.account_holder.presence
        end

      wise_transfer = ActiveRecord::Base.transaction do
        transfer = WiseTransfer.create!(
          user: as,
          event:,
          amount:,
          currency:,
          payment_for: name,
          recipient_name: account_holder || user.full_name,
          recipient_email: user.email,
          address_city: payout_method.address_city,
          address_line1: payout_method.address_line1,
          address_line2: payout_method.address_line2,
          address_postal_code: payout_method.address_postal_code,
          address_state: payout_method.address_state,
          bank_name: payout_method.bank_name,
          recipient_country: payout_method.recipient_country,
          recipient_information: payout_method.recipient_information,
          allow_unsupported_recipient: true, # already approved, so let it through
        )

        mark_rejected!(skip_mailer: true, track_activity: false)

        transfer
      end

      # The transfer's ledger item only exists once its pending transaction
      # commits, so the comment linking to it, the comment left on it and the
      # receipts that belong on it all wait until after the transaction above.
      ledger_item = wise_transfer.reload_ledger_item # the association was cached as nil while the transfer's pending transaction was being created
      comments.create!(content: "Converted to Wise transfer by @#{as.email} for processing: #{Rails.application.routes.url_helpers.ledger_item_url(ledger_item)}", user: User.system_user)
      ledger_item.comments.create!(content: "Created from reimbursement report #{Rails.application.routes.url_helpers.reimbursement_report_url(hashid)}", user: User.system_user)

      expenses.each do |expense|
        expense.receipts.each do |receipt|
          ::ReceiptService::Create.new(
            receiptable: ledger_item,
            uploader: as,
            attachments: [receipt.file.blob],
            upload_method: :duplicate
          ).run!
        end
      end

      wise_transfer
    end

    # Whether a failed payout can be sent again by settling its holding so the
    # nightly job picks it up. A removed (archived) method is treated like a
    # missing one: the report still points at it until the user saves new
    # payout info, and the nightly job would otherwise pay out to it.
    #
    # This diverges from Reimbursement::ReportsController#retry on purpose:
    # Wise payouts are retryable (resaving Wise info resubmits them through
    # the nightly job like any other method), but the admin "Retry payout"
    # button isn't allowed for them yet, so the controller refuses Wise on
    # top of these checks rather than this method claiming Wise reports
    # can't be retried.
    def retryable?
      return false unless payout_holding&.failed?
      return false if payout_method.blank? || payout_method.unsupported? || payout_method.archived?

      true
    end

    private

    def cannot_change_event_when_card_grant_present
      # `_was` catches a same-request card_grant_id nil-out paired with an event_id change.
      if event_id_changed? && (card_grant_id_was.present? || card_grant_id.present?)
        errors.add(:base, "You cannot change the organization of a card grant reimbursement.")
      end
    end

    def reviewer_must_be_eligible
      unless event.present? && eligible_reviewers.exists?(reviewer.id)
        errors.add(:reviewer, "must be a manager of this organization")
      end
    end

    def set_payout_method
      self.legal_entity_payout_method ||= user&.default_payout_method
    end

    def reimburse!
      ActiveRecord::Base.transaction do
        expense_payouts = []

        expenses.approved.each do |expense|
          expense_payouts << Reimbursement::ExpensePayout.create!(amount_cents: -(expense.amount_cents * expense.conversion_rate).floor, event: expense.report.event, expense:)
        end

        return if expense_payouts.empty?

        Reimbursement::PayoutHolding.create!(
          expense_payouts:,
          amount_cents: expense_payouts.sum { |payout| -payout.amount_cents },
          report: self
        )

        mark_reimbursed!
      end
    end

    def payout_method_allowed?
      payout_method.present? && !unsupported_payout_method? && !payout_method_incomplete?
    end

    def invalidate_cached_data
      Rails.cache.delete("cached_wise_transfer_quote_amount_#{id}")

      true
    end

  end
end
