# frozen_string_literal: true

# == Schema Information
#
# Table name: users
#
#  id                                 :bigint           not null, primary key
#  access_level                       :integer          default(0), not null
#  birthday_ciphertext                :text
#  card_locking_suppressed_until      :datetime
#  cards_locked                       :boolean          default(FALSE), not null
#  charge_notifications               :integer          default(0), not null
#  comment_notifications              :integer          default(0), not null
#  creation_method                    :integer
#  email                              :text             not null
#  full_name                          :string
#  joined_as_teenager                 :boolean
#  locked_at                          :datetime
#  monthly_donation_summary           :boolean          default(TRUE)
#  monthly_follower_summary           :boolean          default(TRUE)
#  phone_number                       :text
#  phone_number_verification_bypassed :boolean          default(FALSE), not null
#  phone_number_verified              :boolean          default(FALSE)
#  preferred_name                     :string
#  pretend_is_not_admin               :boolean          default(FALSE), not null
#  receipt_report_option              :integer          default(0), not null
#  running_balance_enabled            :boolean          default(FALSE), not null
#  seasonal_themes_enabled            :boolean          default(TRUE), not null
#  session_validity_preference        :integer          default(259200), not null
#  sessions_reported                  :boolean          default(FALSE), not null
#  slug                               :string
#  subscribed_to_loops_at             :datetime
#  teenager                           :boolean
#  use_two_factor_authentication      :boolean          default(FALSE)
#  verified                           :boolean          default(FALSE), not null
#  created_at                         :datetime         not null
#  updated_at                         :datetime         not null
#  discord_id                         :string
#  payout_method_id                   :bigint
#  payout_method_type                 :string
#  webauthn_id                        :string
#
# Indexes
#
#  index_users_on_discord_id    (discord_id) UNIQUE
#  index_users_on_email         (email) UNIQUE
#  index_users_on_phone_number  (phone_number)
#  index_users_on_slug          (slug) UNIQUE
#  index_users_on_updated_at    (updated_at)
#
class User < ApplicationRecord
  has_paper_trail skip: [:birthday] # ciphertext columns will still be tracked

  include Hashid::Rails
  hashid_config salt: ""

  include PublicIdentifiable
  set_public_id_prefix :usr

  include Commentable
  extend FriendlyId

  include Turbo::Broadcastable

  include ApplicationHelper
  prepend MemoWise

  # Card-locking lock decision, trust, and outstanding/overdue queries. See the concern.
  include CardLocking::CardholderBehavior

  include PublicActivity::Model
  tracked owner: proc{ |controller, record| record }, recipient: proc { |controller, record| record }, only: [:create, :update]

  include PgSearch::Model
  pg_search_scope :search_name, against: [:id, :full_name, :email, :phone_number], associated_against: { email_updates: :original }, using: { tsearch: { prefix: true, dictionary: "english" } }

  friendly_id :slug_candidates, use: :slugged
  scope :admin, -> { where(access_level: [:admin, :superadmin]) }
  # Everyone User#auditor? is true for, pretend_is_not_admin aside.
  scope :auditor, -> { where(access_level: [:auditor, :admin, :superadmin]) }

  enum :receipt_report_option, {
    none: 0,
    weekly: 1,
    monthly: 2,
  }, prefix: :receipt_report, default: :weekly

  enum :access_level, { user: 0, admin: 1, superadmin: 2, auditor: 3 }, scopes: false, default: :user

  enum :creation_method, {
    login: 0,
    reimbursement_report: 1,
    organizer_position_invite: 2,
    card_grant: 3,
    grant: 4,
    application_form: 5,
    first_robotics_form: 6
  }

  has_many :logins
  has_many :applications, class_name: "Event::Application", inverse_of: :user
  has_many :login_codes
  has_many :backup_codes, class_name: "User::BackupCode", inverse_of: :user, dependent: :destroy
  has_many :user_sessions, class_name: "User::Session", dependent: :destroy
  has_many :organizer_position_invites, dependent: :destroy
  has_many :organizer_position_invite_requests, class_name: "OrganizerPositionInvite::Request", inverse_of: :requester, dependent: :destroy
  has_many :contracts, through: :organizer_position_invites
  has_many :organizer_positions
  has_many :reader_organizer_positions, -> { where(organizer_positions: { role: :reader }) }, class_name: "OrganizerPosition", inverse_of: :user
  has_many :webauthn_credentials
  has_many :mailbox_addresses
  has_many :api_tokens
  has_many :api_authorizations
  has_many :email_updates, class_name: "User::EmailUpdate", inverse_of: :user
  has_many :ledger_items, class_name: "Ledger::Item", inverse_of: :author

  has_many :affiliations, class_name: "Event::Affiliation", inverse_of: :affiliable, as: :affiliable
  accepts_nested_attributes_for :affiliations

  has_many :referral_programs, class_name: "Referral::Program", inverse_of: :creator
  has_many :referral_links, class_name: "Referral::Link", inverse_of: :creator

  has_many :raffles

  has_many :messages, class_name: "Ahoy::Message", as: :user

  has_many :events, through: :organizer_positions
  has_many :reader_events, through: :reader_organizer_positions, class_name: "Event", source: :event

  has_many :event_follows, class_name: "Event::Follow"
  has_many :followed_events, through: :event_follows, source: :event

  has_many :managed_events, inverse_of: :point_of_contact, class_name: "Event"

  has_many :event_groups, class_name: "Event::Group"

  has_many :emburse_transfers
  has_many :emburse_card_requests
  has_many :emburse_cards
  has_many :emburse_transactions, through: :emburse_cards

  has_one :stripe_cardholder
  accepts_nested_attributes_for :stripe_cardholder, update_only: true
  has_many :stripe_cards, through: :stripe_cardholder
  has_many :stripe_authorizations, through: :stripe_cards
  has_many :receipts

  has_many :reimbursement_reports, class_name: "Reimbursement::Report"
  has_many :reimbursement_events, -> { distinct }, through: :reimbursement_reports, source: :event
  has_many :created_reimbursement_reports, class_name: "Reimbursement::Report", foreign_key: "invited_by_id", inverse_of: :inviter
  has_many :assigned_reimbursement_reports, class_name: "Reimbursement::Report", foreign_key: "reviewer_id", inverse_of: :reviewer

  has_many :jobs, as: :entity, class_name: "Employee"
  has_many :job_payments, through: :jobs, source: :payments, class_name: "Employee::Payment"

  has_many :card_grants

  has_many :ach_transfers, inverse_of: :creator
  has_many :checks, inverse_of: :creator
  has_many :disbursements, inverse_of: :requested_by
  has_many :increase_checks
  has_many :wise_transfers

  has_many :check_deposits, inverse_of: :created_by
  has_many :invoices, inverse_of: :creator

  has_one_attached :profile_picture do |picture|
    picture.variant :avatar, resize_to_fill: [256, 256]
  end
  validates :profile_picture, size: { less_than_or_equal_to: 10.megabytes }, if: -> { attachment_changes["profile_picture"].present? }

  has_many :w9s, class_name: "W9", as: :entity

  has_one :unverified_totp, -> { where(aasm_state: :unverified) }, class_name: "User::Totp", inverse_of: :user
  has_one :totp, -> { where(aasm_state: :verified) }, class_name: "User::Totp", inverse_of: :user

  # Legacy: payout methods now live on the personal legal entity (default_payout_method).
  # Kept only so the payout form's `fields_for :payout_method` yields payout_method_attributes params.
  belongs_to :payout_method, polymorphic: true, optional: true
  validate :auditors_must_be_verified
  accepts_nested_attributes_for :payout_method

  has_many :legal_entity_users
  has_many :legal_entities, through: :legal_entity_users
  # has_one :through needs a singular intermediate, so hop through a person-scoped join row.
  has_one :person_legal_entity_user, -> { where(legal_entity_id: LegalEntity.not_archived.where(entity_type: :person).select(:id)) }, class_name: "LegalEntityUser", inverse_of: :user
  has_one :personal_legal_entity, through: :person_legal_entity_user, source: :legal_entity
  has_one :default_payout_method, through: :personal_legal_entity

  has_many :payments_received, through: :legal_entities, source: :payments
  has_many :payroll_positions, through: :legal_entities

  has_many :managing_payroll_positions, class_name: "Payroll::Position", inverse_of: :manager

  has_encrypted :birthday, type: :date

  include HasMetrics

  include HasTasks

  before_save :sync_teenager_columns, if: :should_sync_teenager_columns?

  before_save :clear_pretend_is_not_admin, if: -> { pretend_is_not_admin? && !admin_override_pretend? }

  before_create :format_number
  before_save :on_phone_number_update
  validate :second_factor_present_for_2fa

  after_update :update_stripe_cardholder, if: -> { phone_number_previously_changed? || email_previously_changed? || phone_number_verified_previously_changed? }
  after_create :create_legal_entity

  after_update :sign_out_unverified_sessions, if: -> { verified_previously_changed? && verified? }

  after_update_commit :send_onboarded_email, if: -> { was_onboarding? && !onboarding? }

  # Logged inside the save's transaction (not after commit) so it rolls back
  # with the change, and so a later save in the same transaction can't hide
  # the change from `saved_change_to_phone_number?`.
  after_update :create_phone_number_changed_activity, if: :saved_change_to_phone_number?

  after_update :queue_sync_with_loops_job, if: :verified?

  after_update :update_draft_applications, if: -> { birthday_previously_changed? }

  after_update :update_legal_entity_name, if: -> { full_name_previously_changed? }

  before_update :set_default_seasonal_theme

  validates_presence_of :full_name, if: -> { full_name_in_database.present? }
  validates_presence_of :birthday, if: -> { birthday_ciphertext_in_database.present? }

  validate :must_be_13_or_older, if: :will_save_change_to_birthday?

  def must_be_13_or_older
    return if birthday.blank?

    calculated_age = age_on(Date.current)
    if calculated_age && calculated_age < 13
      errors.add(:birthday, "You must be at least 13 years old")
    end
  end

  validates :full_name, format: {
    with: /\A[a-zA-ZàáâäãåąčćęèéêëėįìíîïłńòóôöõøùúûüųūÿýżźñçčšžÀÁÂÄÃÅĄĆČĖĘÈÉÊËÌÍÎÏĮŁŃÒÓÔÖÕØÙÚÛÜŲŪŸÝŻŹÑßÇŒÆČŠŽ∂ð.,'-]+ [a-zA-ZàáâäãåąčćęèéêëėįìíîïłńòóôöõøùúûüųūÿýżźñçčšžÀÁÂÄÃÅĄĆČĖĘÈÉÊËÌÍÎÏĮŁŃÒÓÔÖÕØÙÚÛÜŲŪŸÝŻŹÑßÇŒÆČŠŽ∂ð.,' -]+\z/,
    message: "must contain your first and last name, and only contain characters in the latin alphabet.", allow_blank: true,
  }

  validates :email, uniqueness: true, presence: true
  validates_email_format_of :email
  normalizes :email, with: ->(email) { email.strip.downcase }
  EMAIL_TYPO_MESSAGE = lambda do |user, _|
    fix = EmailTypoDomains.suggestion_for(user.email)
    fix ? "looks like a typo. Did you mean #{user.email.sub(/@.+/, "@#{fix}")}?" : Nondisposable.configuration.error_message
  end
  validates :email, nondisposable: { message: EMAIL_TYPO_MESSAGE }, on: :create

  validates :phone_number, phone: { allow_blank: true }

  validates :preferred_name, length: { maximum: 30 }
  validates :preferred_name, format: {
    with: /\A[a-zA-ZàáâäãåąčćęèéêëėįìíîïłńòóôöõøùúûüųūÿýżźñçčšžÀÁÂÄÃÅĄĆČĖĘÈÉÊËÌÍÎÏĮŁŃÒÓÔÖÕØÙÚÛÜŲŪŸÝŻŹÑßÇŒÆČŠŽ∂ð.,' -]+\z/,
    message: "must only contain characters in the latin alphabet.", allow_blank: true,
  }, if: :preferred_name_changed?

  validates(:session_validity_preference, presence: true, inclusion: { in: SessionsHelper::SESSION_DURATION_OPTIONS.values })

  validate :profile_picture_format

  validate(:admins_cannot_disable_2fa, on: :update)

  validates :discord_id, uniqueness: { message: "is already linked to another user. Please contact hcb@hackclub.com if this is unexpected." }, allow_nil: true

  enum :comment_notifications, { all_threads: 0, my_threads: 1, no_threads: 2 }

  enum :charge_notifications, { email_and_sms: 0, email: 1, sms: 2, nothing: 3 }, prefix: :charge_notifications

  comma do
    id
    name
    slug "url" do |slug| "https://hcb.hackclub.com/users/#{slug}/admin" end
    email
    card_charges_missing_receipt "Missing Receipts" do |items| items.count end
  end

  include ApiEventEmitting
  emits_api_events as: "user", user: :itself, audience: :user, only: %i[updated],
                   watch: %i[full_name preferred_name email phone_number phone_number_verified birthday_ciphertext seasonal_themes_enabled
                             comment_notifications charge_notifications monthly_donation_summary monthly_follower_summary cards_locked
                             discord_id access_level]

  # The v5 API's fields. `name` falls back to the email address, so it isn't one.
  def api_name = preferred_name.presence || full_name.presence
  def hcb_staff = admin_override_pretend?
  def discord_linked = discord_id.present?
  def staff_role = { "auditor" => "auditor", "admin" => "admin", "superadmin" => "admin" }.fetch(access_level, "none")

  API_COMMENT_EMAILS = { "all_threads" => "all_threads", "my_threads" => "my_threads", "none" => "no_threads" }.freeze
  API_CHARGE_NOTIFICATIONS = { "email_and_sms" => "email_and_sms", "email" => "email", "sms" => "sms", "none" => "nothing" }.freeze

  def notification_settings
    {
      comment_emails: API_COMMENT_EMAILS.key(comment_notifications),
      card_charge_notifications: API_CHARGE_NOTIFICATIONS.key(charge_notifications),
      monthly_donation_summary: monthly_donation_summary || false,
      monthly_follower_summary: monthly_follower_summary || false,
    }
  end

  # Changes only the settings it's given.
  def notification_settings=(settings)
    settings = settings.to_h.symbolize_keys
    self.comment_notifications = API_COMMENT_EMAILS.fetch(settings[:comment_emails]) if settings.key?(:comment_emails)
    self.charge_notifications = API_CHARGE_NOTIFICATIONS.fetch(settings[:card_charge_notifications]) if settings.key?(:card_charge_notifications)
    assign_attributes(settings.slice(:monthly_donation_summary, :monthly_follower_summary))
  end

  # Nil while card locking is off. `within` is the IDs of the organizations to
  # count, or nil for all.
  def card_locking_status(within: nil)
    return unless CardLocking.enabled?

    overdue = card_locking_overdue_charges
    overdue = overdue.in_organizations(within) if within
    { locked: cards_locked?, overdue_receipt_count: overdue.count }
  end

  SYSTEM_USER_EMAIL = "bank@hackclub.com"
  SYSTEM_USER_ID = 2891

  def self.system_user
    User.find(SYSTEM_USER_ID)
  end

  after_save do
    if use_two_factor_authentication_previously_changed?
      change = use_two_factor_authentication? ? "Two-factor authentication was enabled" : "Two-factor authentication was disabled"
      User::SecurityMailer.security_configuration_changed(user: self, change:).deliver_later
    end

    if phone_number_previously_changed? && phone_number.present? && phone_number_previously_was.present?
      User::SecurityMailer.security_configuration_changed(user: self, change: "Phone number was changed to #{phone_number}").deliver_later
    end
  end

  scope :last_seen_within, ->(ago) {
    where(id: User::Session.not_impersonated.where(last_seen_at: ago..).select(:user_id))
      .or(where(id: ApiToken.from_trusted_application.where(last_used_at: ago..).select(:user_id)))
  }
  scope :currently_online, -> { last_seen_within(15.minutes.ago) }
  scope :active, -> { last_seen_within(30.days.ago) }
  scope :active_teenager, -> { last_seen_within(30.days.ago).where(teenager: true) }
  def active? = last_seen_at && (last_seen_at >= 30.days.ago)

  # true if this user has any admin-only comments left on their profile.
  # relies on `comments` being preloaded to avoid N+1s when checked in a loop.
  def admin_comments?
    comments.to_a.any?(&:admin_only?)
  end

  # an auditor is an admin who can only view things.
  # auditor? takes into account an admin user's preference
  # to pretend to be a non-admin, normal user
  def auditor?(override_pretend: false)
    has_auditor_role = ["auditor", "admin", "superadmin"].include?(self.access_level)
    return has_auditor_role if override_pretend

    has_auditor_role && !self.pretend_is_not_admin
  end

  # admin? by default, takes into account an admin user's preference
  # to pretend to be a non-admin, normal user
  def admin?(override_pretend: false)
    has_admin_role = ["admin", "superadmin"].include?(self.access_level)
    return has_admin_role if override_pretend

    has_admin_role && !self.pretend_is_not_admin
  end

  # admin_override_pretend? ignores an admin user's
  # preference to pretend not to be an admin.
  def admin_override_pretend?
    ["auditor", "admin", "superadmin"].include?(self.access_level)
  end

  # make_admin! and remove_admin! are used from the Rails console to grant
  # and revoke admin access. Nothing in the codebase calls remove_admin!,
  # so please don't remove it as dead code.
  def make_admin!
    admin!
  end

  def remove_admin!
    user!
  end

  def first_name(legal: false)
    @first_name ||= (namae(legal:)&.given || namae(legal:)&.particle)&.split(" ")&.first
  end

  def last_name(legal: false)
    @last_name ||= namae(legal:)&.family&.split(" ")&.last
  end

  def initial_name
    # A name without any letters ("- -") has no first or last name
    @initial_name ||= if name.strip.split(" ").count == 1 || (first_name || last_name).nil?
                        name
                      else
                        "#{(first_name || last_name)[0..20]} #{(last_name || first_name)[0, 1]}"
                      end
  end

  def safe_name
    # stripe requires names to be 24 chars or less, and must include a last name
    return name unless name.length > 24
    return full_name unless full_name.length > 24

    initial_name
  end

  def name
    preferred_name.presence || full_name.presence || email_handle
  end

  def possessive_name
    possessive(name)
  end

  def initials
    words = name.split(/[^[[:word:]]]+/)
    words.any? ? words.map(&:first).join.upcase : name
  end

  # HCB stores no timezone preference, so this infers one from sessions, whose
  # timezone the browser reports at sign-in. A guess, only ever for presenting a
  # time back to the user. Never compute a deadline from it.
  #
  # Takes the most common value across recent sessions rather than the latest, so
  # a trip does not repoint someone's timezone for a fortnight after they get
  # home. Ties go to the more recent. A VPN needs no handling: the browser reads
  # this from the operating system, not from the IP address, so tunnelling through
  # another country does not change it.
  #
  # Most values are IANA names, but some browsers report things ActiveSupport
  # cannot resolve ("Etc/Unknown", "UTC+480", bare offsets). Those are skipped in
  # favour of the next best candidate rather than falling straight to the default.
  DEFAULT_TIMEZONE = ActiveSupport::TimeZone["America/New_York"]
  TIMEZONE_SESSION_SAMPLE = 20

  def assumed_timezone
    reported = user_sessions.where.not(timezone: [nil, ""])
                            .order(Arel.sql("COALESCE(last_seen_at, created_at) DESC"))
                            .limit(TIMEZONE_SESSION_SAMPLE)
                            .pluck(:timezone)

    reported.tally
            .sort_by { |zone, count| [-count, reported.index(zone)] }
            .each { |zone, _count| return ActiveSupport::TimeZone[zone] || next }

    DEFAULT_TIMEZONE
  end

  # gary@hackclub.com → g***y@hackclub.com
  # gt@hackclub.com → g*@hackclub.com
  # g@hackclub.com → g@hackclub.com
  def redacted_email
    handle, domain = email.split("@")
    redacted_handle =
      if handle.length <= 2
        handle[0] + "*" * (handle.length - 1)
      else
        "#{handle[0]}***#{handle[-1]}"
      end
    "#{redacted_handle}@#{domain}"
  end

  def pretty_phone_number
    Phonelib.parse(self.phone_number).national
  end

  def admin_dropdown_description
    "#{name} (#{email})"
  end

  def birthday?
    birthday.present? && birthday.month == Date.today.month && birthday.day == Date.today.day
  end

  def seasonal_themes_disabled?
    !seasonal_themes_enabled?
  end

  # Memoized since the settings dropdown renders on many pages.
  def show_tax_settings?
    return @show_tax_settings if defined?(@show_tax_settings)

    @show_tax_settings = legal_entities.any? { |le| le.tax_form_required? || le.completed_tax_form? }
  end

  # Whether this user is allowed to issue stripe cards and activate card grants.
  # Admins can grant `phone_number_verification_bypassed` to unblock a user who
  # can't complete SMS verification; it deliberately leaves the number itself
  # unverified.
  def phone_number_verified_or_bypassed?
    phone_number_verified? || phone_number_verification_bypassed?
  end

  def phone_number_for_stripe
    return nil unless phone_number_verified?
    return nil unless StripeCardholder.phone_number_supported?(phone_number)

    phone_number
  end

  def locked?
    locked_at.present?
  end

  def locked_by
    # find(nil) returns ActiveRecord::RecordNotFound
    # find_by(id: nil) returns nil
    User.find_by(id: self.versions.where_object_changes_from(locked_at: nil).last&.whodunnit)
  end

  def lock!
    update!(locked_at: Time.now)

    stripe_cards.active.find_each(&:freeze!)

    # Invalidate all sessions
    user_sessions.update_all(signed_out_at: Time.now, expiration_at: Time.now)
    revoke_api_access!
  end

  def unlock!
    # Tokens revoked by `lock!` stay revoked; OAuth apps have to be re-authorized.
    update!(locked_at: nil)
  end

  # Revokes every API token, not only the accessible ones: an expired OAuth
  # access token keeps its refresh token on the same row, and Doorkeeper's
  # refresh grant only checks that row's revocation, so skipping expired tokens
  # would let OAuth clients keep minting new access tokens after a lock.
  # Authorization codes and approved device codes can still be exchanged for a
  # token too, so those go as well.
  def revoke_api_access!
    api_tokens.not_revoked.update_all(revoked_at: Time.current)
    Doorkeeper::AccessGrant.where(resource_owner_id: id, revoked_at: nil).update_all(revoked_at: Time.current)
    Doorkeeper::DeviceAuthorizationGrant::DeviceGrant.where(resource_owner_id: id).delete_all
  end

  def onboarding?
    # in_database to prevent a blank name update attempt from triggering onboarding.
    full_name_in_database.blank?
  end

  def was_onboarding?
    full_name_before_last_save.blank? && full_name_previously_changed?
  end

  def active_mailbox_address
    self.mailbox_addresses.activated.first
  end

  def receipt_bin
    User::ReceiptBin.new(self)
  end

  # This cardholder's Stripe card charges that still need a receipt, pending
  # and settled alike: what the Receipt Bin lists, and what card locking counts
  # (its outstanding pile is the settled, enforcement-era part of this; see
  # CardLocking::CardholderBehavior). The item's own missing receipt logic.
  def card_charges_missing_receipt
    Ledger::Item.card_charges_for_cardholder(id).missing_receipt
  end

  def email_address_with_name(full_name: false)
    display_name = full_name ? (self.full_name.presence || name) : name
    ActionMailer::Base.email_address_with_name(email, display_name)
  end

  def hack_clubber?
    return events.organized_by_hack_clubbers.any?
  end

  def age_on(date)
    return unless birthday

    dob = birthday.to_date
    y = date.year

    # Safely handle leap years. Clamp the day to the number of days in dob.month for given year.
    day = [dob.day, Time.days_in_month(dob.month, y)].min
    bday_this_year = Date.new(y, dob.month, day)

    age = y - dob.year
    age -= 1 if date < bday_this_year
    age
  end

  def age
    age_on(Date.current)
  end

  def is_teenager?
    return age <= 18 if birthday.present?

    first_robotics_student?
  end

  def is_minor?
    age&.<(18)
  end

  def was_teenager_on_join?
    return age_on(created_at || Time.current) <= 18 if birthday.present?

    first_robotics_student?
  end

  FIRST_STUDENT_ROLES = %w[student_leader student_member].freeze

  def first_robotics_student?
    affiliations.any? { |a| a.is_first? && FIRST_STUDENT_ROLES.include?(a.role) }
  end

  def last_seen_at
    [
      user_sessions.not_impersonated.maximum(:last_seen_at),
      api_tokens.from_trusted_application.maximum(:last_used_at)
    ].compact.max
  end

  def last_login_at
    user_sessions.not_impersonated.maximum(:created_at)
  end

  def email_charge_notifications_enabled?
    charge_notifications_email? || charge_notifications_email_and_sms?
  end

  def sms_charge_notifications_enabled?
    charge_notifications_sms? || charge_notifications_email_and_sms?
  end

  def queue_sync_with_loops_job
    new_user = was_onboarding? && !onboarding?
    User::SyncUserToLoopsJob.perform_later(user_id: id, new_user:)
  end

  def only_card_grant_user?
    card_grants.any? && events.none?
  end

  def backup_codes_enabled?
    backup_codes.active.any?
  end

  def generate_backup_codes!
    backup_codes.previewed.destroy_all

    codes = []
    ActiveRecord::Base.transaction do
      while codes.size < 10
        code = SecureRandom.alphanumeric(10)
        next if codes.include?(code)

        backup_codes.create!(code: code)
        codes << code
      end
    end

    codes
  end

  def activate_backup_codes!
    ActiveRecord::Base.transaction do
      backup_codes.active.map(&:mark_discarded!)
      backup_codes.previewed.map(&:mark_active!)
    end
    User::BackupCodeMailer.with(user_id: id).new_codes_activated.deliver_now
  end

  def redeem_backup_code!(code)
    backup_codes.active.each do |backup_code|
      next unless backup_code.authenticate_code(code)

      ActiveRecord::Base.transaction do
        backup_code = User::BackupCode
                      .lock # performs a SELECT ... FOR UPDATE https://www.postgresql.org/docs/current/sql-select.html#SQL-FOR-UPDATE-SHARE
                      .active # makes sure that it hasn't already been used
                      .find(backup_code.id) # will raise `ActiveRecord::NotFound` and abort the transaction
        backup_code.mark_used!
        return true
      end
    end

    false
  end

  def disable_backup_codes!
    ActiveRecord::Base.transaction do
      backup_codes.previewed.destroy_all
      backup_codes.active.map(&:mark_discarded!)
    end
    BackupCodeMailer.with(user_id: id).backup_codes_disabled.deliver_now
  end

  def needs_to_enable_2fa?
    admin_override_pretend? && !use_two_factor_authentication
  end


  def managed_active_teenagers_count
    User.active_teenager.joins(organizer_positions: :event).where(events: { id: managed_events }).distinct.count
  end

  # Total new teens via referrals links created by this user (admin)
  def new_teenagers_from_referrals_count
    self.referral_links.sum { |link| link.new_teenagers.size }
  end

  def has_discord_account?
    discord_id.present?
  end

  def discord_account
    return unless discord_id.present?

    @discord_bot ||= Discordrb::Bot.new token: Credentials.fetch(:DISCORD__BOT_TOKEN)

    @discord_account ||= @discord_bot.user(discord_id)
  end

  def preferred_login_methods
    factors = logins.complete.last&.authentication_factors&.filter_map { |key, value| key.to_sym if value }

    factors&.sort_by { |factor| Login::AUTHENTICATION_FACTORS.index(factor) } || []
  end

  def only_draft_application?
    return false unless events.none? && card_grants.none? &&
                        organizer_position_invites.none? && contracts.none? &&
                        reimbursement_reports.none?

    apps = applications.limit(2).to_a

    apps.size == 1 && (apps.first.draft? || apps.first.submitted? || apps.first.under_review?)
  end

  def phone_number_update_count(since:)
    versions.where(created_at: since..).where("object_changes ? 'phone_number'").count
  end

  def readable_events
    @readable_events ||= accessible_events(roles: OrganizerPosition.roles.keys)
  end

  def manageable_events
    @manageable_events ||= accessible_events(roles: ["manager"])
  end

  # Organizations this user is a member or manager of, including through a
  # parent organization.
  def member_events
    @member_events ||= accessible_events(roles: ["member", "manager"])
  end

  # Organizations this user can send an HCB transfer from.
  def disbursement_source_events
    manageable_events.not_hidden.not_demo_mode
  end

  # Organizations this user can start a reimbursement report for themselves on:
  # the ones they're on, plus ones with a public reimbursement page that they've
  # filed a report with before.
  def reimbursement_report_events
    Event.where(id: events.not_demo_mode.select(:id))
         .or(Event.where(id: reimbursement_events.where(public_reimbursement_page_enabled: true).select(:id)))
  end

  # Organizations this user can issue themselves a card on. Readers can't.
  def stripe_card_events
    events.not_demo_mode.where.not(id: reader_events.select(:id))
  end

  def show_first_dashboard?
    affiliations.where(name: "first").exists?
  end

  def redirect_to_first_dashboard?
    show_first_dashboard? && card_grants.none? && events.none? && organizer_position_invites.none?
  end

  def to_combobox_display
    full_name.presence&.strip || email
  end

  def unverified?
    !verified?
  end

  def pending_payments_received
    payments_received.pending_legal_entity + unassociated_payments_received
  end

  def unassociated_payments_received
    Payment.pending_legal_entity.left_joins(payee: :legal_entity).where(
      "(payees.legal_entity_id IS NULL OR legal_entities.managing_event_id IS NOT NULL) AND payees.email = :email",
      email:
    ).distinct
  end

  def onboarding_contractor_positions
    Payroll::Position.where(aasm_state: :onboarding)
                     .left_joins(payee: { legal_entity: :legal_entity_users })
                     .where(
                       "legal_entity_users.user_id = :uid OR ((payees.legal_entity_id IS NULL OR legal_entities.managing_event_id IS NOT NULL) AND payees.email = :email)",
                       uid: id, email:
                     )
                     .includes(payee: :event)
                     .distinct
  end

  private

  # Pictures aren't columns, so `watch` can't name them
  def api_event_worthy_change? = super || attachment_changes.key?("profile_picture")

  def create_legal_entity
    legal_entities.create!(entity_type: :person, name: full_name)
  end

  def auditors_must_be_verified
    if auditor? && !verified?
      errors.add(:verified, "must be true for auditors")
    end
  end

  def sign_out_unverified_sessions
    user_sessions.not_expired.unverified.update_all(signed_out_at: Time.now, expiration_at: Time.now)
  end

  def accessible_events(roles:)
    event_ids = User::PermissionsOverview.new(user: self).role_by_event_id.select { |_, role| role.in?(roles) }.keys
    Event.where(id: event_ids)
  end

  def update_stripe_cardholder
    cardholder = stripe_cardholder
    return unless cardholder&.stripe_id.present?

    cardholder.update!(
      stripe_email: email,
      stripe_phone_number: phone_number_for_stripe,
    )
  end

  def namae(legal: false)
    if legal
      @legal_namae ||= Namae.parse(full_name).first
    else
      @namae ||= Namae.parse(name).first || Namae.parse(name_simplified).first || Namae::Name.new(given: name_simplified)
    end
  end

  def name_simplified
    name.split(/[^[[:word:]]]+/).join(" ")
  end

  def email_handle
    @email_handle ||= email.split("@").first
  end

  def slug_candidates
    slug = normalize_friendly_id self.name
    # From https://github.com/norman/friendly_id/issues/480
    sequence = User.where("slug LIKE ?", "#{slug}-%").size + 2
    [slug, "#{slug} #{sequence}"]
  end

  def profile_picture_format
    return unless profile_picture.attached?
    return if profile_picture.blob.content_type.start_with?("image/") && profile_picture.blob.variable?

    profile_picture.purge_later
    errors.add(:profile_picture, "needs to be an image")
  end

  def format_number
    self.phone_number = Phonelib.parse(self.phone_number).sanitized
  end

  def create_phone_number_changed_activity
    previous, current = saved_change_to_phone_number.map { |number| number.to_s.gsub(/\D/, "") }
    # `format_number` strips the `+` on create, so the edit form's E.164 value
    # can differ from what's stored without the number itself changing.
    return if previous == current

    change = if previous.blank?
               "added"
             elsif current.blank?
               "removed"
             else
               "changed"
             end

    parameters = { "change" => change }
    # Only the last four digits, and nothing at all for a removal: the full
    # history is in PaperTrail, and activities are broadcast to every admin.
    parameters["last_four"] = current.last(4) unless change == "removed"

    create_activity(key: "user.phone_changed", owner: phone_number_change_actor, recipient: self, parameters:)
  end

  # The model can't see `current_user`, so credit whoever PaperTrail says made
  # this request (set by `ApplicationController#set_paper_trail_whodunnit`).
  # Falls back to the user themself outside a request, e.g. in a job.
  def phone_number_change_actor
    whodunnit = PaperTrail.request.whodunnit
    (whodunnit.present? && User.find_by(id: whodunnit.to_s)) || self
  end

  def on_phone_number_update
    # if we previously have a phone number and the phone number is not null
    if phone_number_changed?
      # turn this off until they reverify
      self.phone_number_verified = false
    end
  end

  def second_factor_present_for_2fa
    return unless use_two_factor_authentication?
    return if totp.present? || webauthn_credentials.any?

    # on_phone_number_update marks a changed phone number as unverified after
    # validation, so a changed number can't count as the second factor.
    if persisted? && phone_number_changed? && phone_number_verified_was
      errors.add(:phone_number, "can't be changed while it's your only second authentication factor. Add another factor or disable two-factor authentication first.")
    elsif !phone_number_verified?
      errors.add(:use_two_factor_authentication, "can not be enabled without a second authentication factor")
    end
  end

  def admins_cannot_disable_2fa
    return unless use_two_factor_authentication_changed?
    return if Rails.env.development?

    if needs_to_enable_2fa?
      errors.add(:use_two_factor_authentication, "cannot be disabled for admin accounts")
    end
  end

  def set_default_seasonal_theme
    return unless birthday_changed?
    # Skip if user ever updated their seasonal_themes_enabled setting
    return if versions.where_attribute_changes(:seasonal_themes_enabled).any?

    self.seasonal_themes_enabled = is_teenager?
  end

  def send_onboarded_email
    UserMailer.onboarded(user: self).deliver_later
  end

  def update_draft_applications
    applications.draft.each { |application| application.update!(teen_led: is_teenager?) }
  end

  def update_legal_entity_name
    personal_legal_entity.update!(name: full_name)
  end

  def should_sync_teenager_columns?
    new_record? || will_save_change_to_birthday? || pending_affiliation_changes?
  end

  def pending_affiliation_changes?
    return false unless association(:affiliations).loaded?

    affiliations.any? { |a| a.new_record? || a.changed? || a.marked_for_destruction? }
  end

  def sync_teenager_columns
    self.teenager = is_teenager?
    self.joined_as_teenager = was_teenager_on_join?
  end

  def clear_pretend_is_not_admin
    self.pretend_is_not_admin = false
  end

end
