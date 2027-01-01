# frozen_string_literal: true

# == Schema Information
#
# Table name: events
#
#  id                                           :bigint           not null, primary key
#  aasm_state                                   :string           not null
#  activated_at                                 :datetime
#  address                                      :text
#  country                                      :integer
#  deleted_at                                   :datetime
#  demo_mode                                    :boolean          default(FALSE), not null
#  description                                  :text
#  donation_header_image_focal_x                :float            default(50.0), not null
#  donation_header_image_focal_y                :float            default(50.0), not null
#  donation_header_image_zoom                   :float            default(1.0), not null
#  donation_page_enabled                        :boolean          default(TRUE)
#  donation_page_message                        :text
#  donation_reply_to_email                      :text
#  donation_thank_you_message                   :text
#  donation_tiers_enabled                       :boolean          default(FALSE), not null
#  financially_frozen                           :boolean          default(FALSE), not null
#  hidden_at                                    :datetime
#  holiday_features                             :boolean          default(TRUE), not null
#  is_indexable                                 :boolean          default(TRUE)
#  is_public                                    :boolean          default(TRUE)
#  last_fee_processed_at                        :datetime
#  name                                         :text             not null
#  postal_code                                  :string
#  public_message                               :text
#  public_reimbursement_page_enabled            :boolean          default(FALSE), not null
#  public_reimbursement_page_message            :text
#  reimbursement_reviewer_selection             :string           default("disabled"), not null
#  reimbursements_require_organizer_peer_review :boolean          default(FALSE), not null
#  risk_level                                   :integer
#  short_name                                   :string
#  show_recent_donors                           :boolean          default(FALSE), not null
#  show_top_donors                              :boolean          default(FALSE), not null
#  slug                                         :text
#  stripe_card_shipping_type                    :integer          default(0), not null
#  website                                      :string
#  created_at                                   :datetime         not null
#  updated_at                                   :datetime         not null
#  discord_channel_id                           :string
#  discord_guild_id                             :string
#  emburse_department_id                        :string
#  increase_account_id                          :string           not null
#  parent_id                                    :bigint
#  point_of_contact_id                          :bigint
#
# Indexes
#
#  index_events_on_discord_channel_id   (discord_channel_id) UNIQUE
#  index_events_on_discord_guild_id     (discord_guild_id) UNIQUE
#  index_events_on_parent_id            (parent_id)
#  index_events_on_point_of_contact_id  (point_of_contact_id)
#  index_events_on_slug                 (slug)
#  index_events_on_updated_at           (updated_at)
#
# Foreign Keys
#
#  fk_rails_...  (point_of_contact_id => users.id)
#
class Event < ApplicationRecord
  MIN_WAITING_TIME_BETWEEN_FEES = 5.days

  include Hashid::Rails
  hashid_config salt: ""

  extend FriendlyId

  include PublicIdentifiable
  set_public_id_prefix :org

  include CountryEnumable
  has_country_enum

  include Commentable

  prepend MemoWise

  has_paper_trail
  acts_as_paranoid
  validates_as_paranoid

  validates_email_format_of :donation_reply_to_email, allow_nil: true, allow_blank: true
  normalizes :donation_reply_to_email, with: ->(donation_reply_to_email) { donation_reply_to_email.strip.downcase }
  MAX_DONATION_THANK_YOU_MESSAGE_LENGTH = 500
  validates :donation_thank_you_message, length: { maximum: MAX_DONATION_THANK_YOU_MESSAGE_LENGTH }
  MAX_SHORT_NAME_LENGTH = 16
  validates :short_name, length: { maximum: MAX_SHORT_NAME_LENGTH }, allow_blank: true
  # Only checked when they change, so that organizations saved with a longer
  # value before these limits existed can still be updated.
  MAX_LENGTHS = { name: 255, description: 5_000, public_message: 5_000, address: 1_000, website: 2_000 }.freeze
  MAX_LENGTHS.each do |attribute, maximum|
    validates attribute, length: { maximum: }, if: :"#{attribute}_changed?"
  end

  include AASM
  include PgSearch::Model
  pg_search_scope :search_name, against: [:name, :slug, :id], using: { tsearch: { prefix: true, dictionary: "simple" } }

  monetize :total_fees_v2_cents

  default_scope { order(id: :asc) }

  scope :active, -> {
    includes(canonical_event_mappings: :canonical_transaction)
      .where("canonical_transactions.created_at > ?", 1.year.ago)
      .references(:canonical_transaction)
  }

  scope :inactive, -> { where.not(id: Event.active.pluck(:id)) }

  scope :pending, -> { where(aasm_state: :pending) }
  scope :transparent, -> { where(is_public: true) }
  scope :not_transparent, -> { where(is_public: false) }
  # Organizations anyone can open, signed in or not. Keep in sync with
  # `#publicly_visible?`.
  scope :publicly_visible, -> { transparent.approved.not_demo_mode }
  scope :indexable, -> { where(is_public: true, is_indexable: true, demo_mode: false) }
  scope :omitted, -> { includes(:plan).where(plan: { type: Event::Plan.that(:omit_stats).collect(&:name) }) }
  scope :not_omitted, -> { includes(:plan).where.not(plan: { type: Event::Plan.that(:omit_stats).collect(&:name) }) }
  scope :hidden, -> { where.not(hidden_at: nil) }
  scope :not_hidden, -> { where(hidden_at: nil) }
  scope :funded, -> {
    includes(canonical_event_mappings: :canonical_transaction)
      .where("canonical_transactions.amount_cents > 0")
      .references(:canonical_transaction)
  }
  scope :not_funded, -> { where.not(id: funded) }
  scope :hackathon, -> { includes(:event_tags).where(event_tags: { name: EventTag::Tags::HACKATHON }) }
  scope :organized_by_hack_clubbers, -> { includes(:event_tags).where(event_tags: { name: EventTag::Tags::ORGANIZED_BY_HACK_CLUBBERS }) }
  scope :organized_by_teenagers, -> { includes(:event_tags).where(event_tags: { name: [EventTag::Tags::ORGANIZED_BY_TEENAGERS, EventTag::Tags::ORGANIZED_BY_HACK_CLUBBERS] }) }
  scope :not_organized_by_teenagers, -> { includes(:event_tags).where.not(event_tags: { name: [EventTag::Tags::ORGANIZED_BY_TEENAGERS, EventTag::Tags::ORGANIZED_BY_HACK_CLUBBERS] }).or(includes(:event_tags).where(event_tags: { name: nil })) }
  scope :robotics_team, -> { includes(:event_tags).where(event_tags: { name: EventTag::Tags::ROBOTICS_TEAM }) }

  include ApiEventEmitting
  emits_api_events as: "organization", organization: :itself, only: %i[created updated],
                   watch: %i[name slug short_name description website country is_public is_indexable public_message
                             demo_mode financially_frozen hidden_at parent_id address]

  API_FILES = %w[logo background_image donation_header_image stripe_card_logo].freeze

  # In order of precedence: #category uses the first one the organization has.
  CATEGORY_TAGS = {
    "robotics_team" => EventTag::Tags::ROBOTICS_TEAM,
    "hackathon"     => EventTag::Tags::HACKATHON,
    "hack_club"     => EventTag::Tags::HACK_CLUB,
    "climate"       => EventTag::Tags::CLIMATE,
    "nonprofit"     => nil # default category
  }.freeze

  # filter organizations by category
  scope :by_category, ->(category) {
    return all if category.nil?

    # check if tag is in hash
    if (tag = CATEGORY_TAGS[category])
      includes(:event_tags).where(event_tags: { name: tag })
    elsif category == "hack_club_hq"
      # hack_club_hq is stored as a plan not a tag
      includes(:plan).where(event_plans: { type: [Event::Plan::HackClubAffiliate.sti_name, Event::Plan::HackClubHQ.sti_name] })
    elsif category == "nonprofit"
      where.not(id: (CATEGORY_TAGS.keys - ["nonprofit"] + ["hack_club_hq"]).flat_map { |other| unscoped.by_category(other).pluck(:id) })
    else
      # unrecognized category, return nothing, though this should never make it this far since values: constraint
      none
    end
  }

  # Following the convention of Module#ancestors https://apidock.com/ruby/Module/ancestors
  # this returns the id of self as well as all the ancestors,
  # in order from self->parent->grandparent->...
  # We guarantee this order using SEARCH BREADTH FIRST https://www.postgresql.org/docs/current/queries-with.html#QUERIES-WITH-SEARCH
  def ancestor_ids
    [id] + Event.connection.select_values(<<-SQL)
      WITH RECURSIVE parent_events AS (
        SELECT id, parent_id
        FROM events
        WHERE id = #{id}
        UNION ALL
        SELECT e.id, e.parent_id
        FROM events e
        INNER JOIN parent_events pe ON e.id = pe.parent_id
      ) SEARCH BREADTH FIRST BY id SET ordercol
      SELECT id FROM parent_events WHERE id != #{id} ORDER BY ordercol;
    SQL
  end

  def descendant_ids
    Event.connection.select_values(<<-SQL)
      WITH RECURSIVE child_events AS (
        SELECT id, parent_id
        FROM events
        WHERE parent_id = #{id}
        UNION ALL
        SELECT e.id, e.parent_id
        FROM events e
        INNER JOIN child_events ce ON e.parent_id = ce.id
      )
      SELECT id FROM child_events;
    SQL
  end

  # Following the convention of Module#ancestors https://apidock.com/ruby/Module/ancestors
  # this returns self as well as all the ancestors
  def ancestors
    # array_position preserves the order from ancestor_ids; sanitize_sql_array parameterizes the ids so it's statically safe and passes brakeman.
    fetched_ancestor_ids = ancestor_ids
    Event.where(id: fetched_ancestor_ids).reorder(Arel.sql(
                                                    Event.sanitize_sql_array(["array_position(ARRAY[?]::bigint[], events.id)", fetched_ancestor_ids])
                                                  ))
  end

  def descendants
    Event.where(id: descendant_ids)
  end

  # A subquery of the ids of `roots` plus every event nested under them.
  # Like #descendant_ids, these ids skip the paranoid scope, so read them back
  # through ActiveRecord to drop any that are soft deleted.
  def self.self_and_descendant_ids(roots)
    unscoped
      .with_recursive(tree: [
                        unscoped.where(id: roots).select(:id),
                        unscoped.joins("INNER JOIN tree ON events.parent_id = tree.id").select(:id)
                      ])
      .from("tree")
      .select(:id)
  end

  # The direct sub-organizations `user` may see. #visible_descendant_ids walks
  # down from exactly this set, so it comes back empty whenever this does, which
  # is the cheap way to ask whether there is anything to show.
  def visible_subevents(user)
    return subevents if sees_all_descendants?(user)

    subevents.publicly_visible.not_hidden.or(subevents.where(id: reader_event_ids(user)))
  end

  def expandable_subevent_ids(user)
    grandchildren = Event.where(parent_id: visible_subevents(user).select(:id))

    unless sees_all_descendants?(user)
      organized_ids = reader_event_ids(user)
      grandchildren = grandchildren.publicly_visible.not_hidden
                                   .or(grandchildren.where(id: organized_ids))
                                   .or(grandchildren.where(parent_id: organized_ids))
    end

    grandchildren.reorder(nil).distinct.pluck(:parent_id).to_set
  end

  def reader_event_ids(user)
    return [] unless user

    @reader_event_ids ||= {}
    @reader_event_ids[user.id] ||= OrganizerPosition.reader_access.where(user:).pluck(:event_id)
  end

  def sees_all_descendants?(user)
    user&.auditor? || reader_event_ids(user).intersect?(ancestor_ids)
  end

  # The descendants `user` is allowed to see, mirroring EventPolicy#show?
  # (`publicly_visible? || auditor_or_reader?`, where reader access is inherited
  # from any ancestor). Hidden events are treated as private, matching how every
  # other organization list treats `not_hidden`.
  #
  # Traversal stops at an event the user cannot see, so a public event
  # nested under a private one stays hidden too. Surfacing it would reveal that
  # the private organization exists.
  #
  # Like #descendant_ids, these ids skip the paranoid scope, so read them back
  # through ActiveRecord to drop any that are soft deleted.
  def visible_descendant_ids(user)
    return descendant_ids if sees_all_descendants?(user)

    organized_ids = reader_event_ids(user)

    # Guard the empty case rather than let sanitize_sql_array render it, since it
    # turns [] into NULL and `e.id = ANY(ARRAY[NULL])` would make `unlocked` NULL.
    organized =
      if organized_ids.any?
        Event.sanitize_sql_array(["e.id = ANY(ARRAY[?]::bigint[])", organized_ids])
      else
        "FALSE"
      end
    visible = "EXISTS (#{Event.unscoped.publicly_visible.not_hidden.where("events.id = e.id").select("1").to_sql})"

    Event.connection.select_values(<<-SQL)
      WITH RECURSIVE child_events AS (
        SELECT e.id, e.parent_id, #{organized} AS unlocked
        FROM events e
        WHERE e.parent_id = #{id} AND (#{visible} OR #{organized})
        UNION ALL
        SELECT e.id, e.parent_id, (ce.unlocked OR #{organized})
        FROM events e
        INNER JOIN child_events ce ON e.parent_id = ce.id
        WHERE #{visible} OR #{organized} OR ce.unlocked
      )
      SELECT id FROM child_events;
    SQL
  end

  belongs_to :parent, class_name: "Event", optional: true
  has_many :subevents, class_name: "Event", foreign_key: "parent_id"

  MAX_PARENT_DEPTH = 50
  validate(:parent_id_is_acyclical)
  # Roles come down the tree, so moving an organization changes them
  after_save -> { Current.role_at_least_cache = nil }, if: :saved_change_to_parent_id?
  after_rollback -> { Current.role_at_least_cache = nil }

  scope :event_ids_with_pending_fees, -> do
    query = <<~SQL
      ;select event_id, fee_balance from (
      select
      q1.event_id,
      COALESCE(q1.sum, 0) as total_fees,
      COALESCE(q2.sum, 0) as total_fee_payments,
      CEIL(COALESCE(q1.sum, 0)) + CEIL(COALESCE(q2.sum, 0)) as fee_balance

      from (
          select
          f.event_id,
          COALESCE(sum(f.amount_cents_as_decimal), 0) as sum
          from fees f
          inner join events e on e.id = f.event_id
          group by f.event_id
      ) as q1 left outer join (
          select
          cem.event_id,
          COALESCE(sum(ct.amount_cents), 0) as sum
          from canonical_event_mappings cem
          inner join fees f on cem.id = f.canonical_event_mapping_id
          inner join canonical_transactions ct on cem.canonical_transaction_id = ct.id
          inner join events e on e.id = cem.event_id
          and f.reason = 'HACK CLUB FEE'
          group by cem.event_id
      ) q2

      on q1.event_id = q2.event_id
      ) q3
      where fee_balance != 0
      order by fee_balance desc
    SQL

    ActiveRecord::Base.connection.execute(query)
  end

  scope :pending_fees_v2, -> do
    where("(last_fee_processed_at is null or last_fee_processed_at <= ?) and id in (?)", MIN_WAITING_TIME_BETWEEN_FEES.ago, self.event_ids_with_pending_fees.to_a.map { |a| a["event_id"] })
  end

  scope :demo_mode, -> { where(demo_mode: true) }
  scope :not_demo_mode, -> { where(demo_mode: false) }
  scope :filter_demo_mode, ->(demo_mode) { demo_mode.nil? ? all : where(demo_mode:) }
  scope :financially_frozen, -> { where(financially_frozen: true) }
  # Organizations anyone can send an HCB transfer to, listed in the public
  # directory or not. Keep in sync with `#accepts_public_transfers?`.
  scope :accepting_public_transfers, -> { transparent.not_hidden.not_demo_mode.where(financially_frozen: false) }

  before_validation :enforce_transparency_eligibility

  BADGES = {
    # Qualifier must be a method on Event. If the method returns true, the badge
    # will be displayed for the event.
    omit_stats: {
      qualifier: :omit_stats?,
      emoji: "🏦",
      description: "Omitted from stats"
    },
    transparent: {
      qualifier: :is_public?,
      emoji: "📈",
      description: "Transparency mode enabled"
    },
    hidden: {
      qualifier: :hidden_at?,
      emoji: "🕵️‍♂️",
      description: "Hidden"
    },
    organized_by_hack_clubbers: {
      qualifier: :organized_by_hack_clubbers?,
      emoji: "🦕",
      description: "Organized by Hack Clubbers"
    },
    demo_mode: {
      qualifier: :demo_mode?,
      emoji: "🧪",
      description: "Demo Account"
    }
  }.freeze

  aasm do
    # All events should be approved prior to creation
    state :approved, initial: true # Full fiscal sponsorship
    state :rejected # Rejected from fiscal sponsorship

    # DEPRECATED
    state :unapproved # Old spend only events. Deprecated, should not be granted to any new events
    state :pending

    event :mark_pending do
      transitions from: [:awaiting_connect, :approved], to: :pending
    end

    event :mark_approved do
      transitions from: [:awaiting_connect, :pending, :unapproved], to: :approved
    end

    event :mark_rejected do
      transitions to: :rejected # from any state
    end
  end

  friendly_id :name, use: :slugged

  belongs_to :point_of_contact, class_name: "User", optional: true

  # we keep a papertrail of historic plans
  has_many :plans, class_name: "Event::Plan", inverse_of: :event
  has_one :plan, -> { where(aasm_state: :active) }, class_name: "Event::Plan", inverse_of: :event, required: true

  has_one :config, class_name: "Event::Configuration"
  accepts_nested_attributes_for :config

  # Used for tracking slug history
  has_many :slugs, -> { order(id: :desc) }, class_name: "FriendlyId::Slug", as: :sluggable, dependent: :destroy

  has_many :organizer_position_invites, dependent: :destroy
  has_many :organizer_position_invite_links, class_name: "OrganizerPositionInvite::Link"
  has_many :organizer_position_invite_requests, through: :organizer_position_invite_links, source: :requests
  has_many :organizer_positions, dependent: :destroy

  def ancestor_organizer_positions
    OrganizerPosition.where(event_id: ancestor_ids)
  end

  def ancestor_users
    User.where(id: ancestor_organizer_positions.select(:user_id))
  end

  has_many :contracts, through: :organizer_position_invites
  has_many :organizer_position_deletion_requests, through: :organizer_positions, dependent: :destroy
  has_many :users, through: :organizer_positions
  has_many :signees, -> { where(organizer_positions: { is_signee: true }) }, through: :organizer_positions, source: :user
  has_many :managers, -> { where(organizer_positions: { role: :manager }) }, through: :organizer_positions, source: :user
  has_many :readers, -> { where(organizer_positions: { role: :reader }) }, through: :organizer_positions, source: :user
  has_many :g_suites
  has_many :g_suite_accounts, through: :g_suites

  has_many :event_follows, class_name: "Event::Follow", dependent: :destroy
  has_many :followers, through: :event_follows, source: :user

  has_many :fee_relationships
  has_many :transactions, through: :fee_relationships, source: :t_transaction

  has_many :affiliations, class_name: "Event::Affiliation", inverse_of: :affiliable, as: :affiliable

  has_many :stripe_cards
  has_many :stripe_authorizations, through: :stripe_cards
  has_many :stripe_card_personalization_designs, class_name: "StripeCard::PersonalizationDesign", inverse_of: :event

  has_many :emburse_cards
  has_many :emburse_card_requests
  has_many :emburse_transfers
  has_many :emburse_transactions

  has_many :ach_transfers
  has_many :payment_recipients
  has_many :payees
  has_many :payments, through: :payees
  has_many :payroll_positions, through: :payees, class_name: "Payroll::Position"
  has_many :payroll_invoices, through: :payroll_positions, source: :invoices, class_name: "Payroll::Invoice"

  has_many :disbursements
  has_many :incoming_disbursements, class_name: "Disbursement::Incoming"
  has_many :outgoing_disbursements, class_name: "Disbursement::Outgoing", foreign_key: :source_event_id
  has_many :donations
  has_many :donation_payouts, through: :donations, source: :payout
  has_many :recurring_donations
  has_one :donation_goal, dependent: :destroy, class_name: "Donation::Goal"
  has_many :donation_tiers, -> { order(sort_index: :asc) }, dependent: :destroy, class_name: "Donation::Tier"

  has_many :lob_addresses
  has_many :checks, through: :lob_addresses
  has_many :increase_checks

  has_many :paypal_transfers

  has_many :wires

  has_many :wise_transfers

  has_many :sponsors
  has_many :invoices, through: :sponsors
  has_many :payouts, through: :invoices

  has_many :reimbursement_reports, class_name: "Reimbursement::Report"

  has_many :employees
  has_many :employee_payments, through: :employees, source: :payments, class_name: "Employee::Payment"

  has_many :documents

  has_many :canonical_pending_event_mappings, -> { on_main_ledger }
  has_many :canonical_pending_transactions, through: :canonical_pending_event_mappings

  has_many :canonical_event_mappings, -> { on_main_ledger }
  has_many :canonical_transactions, through: :canonical_event_mappings

  has_many :announcements

  scope :engaged, -> {
    Event.where(id: Event.joins(:canonical_transactions)
                         .where("canonical_transactions.date >= ?", 6.months.ago)
                         .distinct)
  }

  has_many :fees
  has_many :bank_fees

  # Organizers order their tags by hand on the settings page (sort_index);
  # tags that have never been dragged sort last, in creation order.
  has_many :tags, -> { order(:sort_index, :id) }
  has_and_belongs_to_many :event_tags

  has_many :event_scoped_tags_events, class_name: "Event::ScopedTagsEvent", dependent: :destroy
  has_many :scoped_tags, through: :event_scoped_tags_events, source: :event_scoped_tag
  has_many :subevent_scoped_tags, class_name: "Event::ScopedTag", foreign_key: :parent_event_id, dependent: :destroy
  accepts_nested_attributes_for :event_scoped_tags_events

  has_one :ledger, -> { where(primary: true) }, inverse_of: :event
  after_create :create_ledger
  has_many :hcb_codes
  has_many :pinned_hcb_codes, -> { includes(hcb_code: [:canonical_transactions, :canonical_pending_transactions]) }, class_name: "HcbCode::Pin"
  has_many :pinned_ledger_items, through: :ledger, source: :pinned_items, class_name: "Ledger::Item"

  has_many :check_deposits

  has_many :subledgers

  has_many :card_grants
  has_one :card_grant_setting
  accepts_nested_attributes_for :card_grant_setting, update_only: true

  has_one :increase_account_number

  has_one :column_account_number, class_name: "Column::AccountNumber"
  delegate :account_number, :routing_number, :bic_code, to: :column_account_number, allow_nil: true

  has_one :application

  has_many :grants

  # Images are only checked when they're uploaded. Some organizations still have
  # one from before its type was restricted (HEIC, WebP, ...), and checking it
  # on every save would reject all of their other changes.
  has_one_attached :donation_header_image
  validates :donation_header_image, content_type: [:png, :jpeg, :webp, :gif], if: -> { attachment_changes["donation_header_image"].present? }
  validates :donation_header_image, size: { less_than_or_equal_to: 10.megabytes }, if: -> { attachment_changes["donation_header_image"].present? }

  DONATION_HEADER_IMAGE_DEFAULT_FOCAL_X = 50.0
  DONATION_HEADER_IMAGE_DEFAULT_FOCAL_Y = 50.0
  DONATION_HEADER_IMAGE_DEFAULT_ZOOM = 1.0
  DONATION_HEADER_IMAGE_MAX_ZOOM = 4
  DONATION_HEADER_IMAGE_CROP_DEFAULTS = {
    donation_header_image_focal_x: DONATION_HEADER_IMAGE_DEFAULT_FOCAL_X,
    donation_header_image_focal_y: DONATION_HEADER_IMAGE_DEFAULT_FOCAL_Y,
    donation_header_image_zoom: DONATION_HEADER_IMAGE_DEFAULT_ZOOM
  }.freeze
  validates :donation_header_image_focal_x, :donation_header_image_focal_y, numericality: { in: 0..100 }
  validates :donation_header_image_zoom, numericality: { in: DONATION_HEADER_IMAGE_DEFAULT_ZOOM..DONATION_HEADER_IMAGE_MAX_ZOOM }
  before_save :reset_donation_header_image_crop, if: -> { attachment_changes["donation_header_image"].present? }
  after_save :clear_assigned_donation_header_image_crop_attrs

  DONATION_HEADER_IMAGE_CROP_DEFAULTS.each_key do |attr|
    define_method(:"#{attr}=") do |value|
      (@assigned_donation_header_image_crop_attrs ||= Set.new) << attr
      super(value)
    end
  end

  has_one_attached :background_image
  validates :background_image, content_type: [:png, :jpeg, :webp, :gif], if: -> { attachment_changes["background_image"].present? }
  validates :background_image, size: { less_than_or_equal_to: 10.megabytes }, if: -> { attachment_changes["background_image"].present? }

  has_one_attached :logo
  validates :logo, content_type: [:png, :jpeg], if: -> { attachment_changes["logo"].present? }
  validates :logo, size: { less_than_or_equal_to: 10.megabytes }, if: -> { attachment_changes["logo"].present? }

  has_one_attached :stripe_card_logo
  validates :stripe_card_logo, content_type: [:png, :jpeg], if: -> { attachment_changes["stripe_card_logo"].present? }
  validates :stripe_card_logo, size: { less_than_or_equal_to: 10.megabytes }, if: -> { attachment_changes["stripe_card_logo"].present? }

  include HasMetrics

  include HasTasks

  include Event::HasReimbursementReviewers

  validate :point_of_contact_is_admin

  include ::UserService::CanOpenDemoMode
  attr_accessor :demo_mode_limit_email

  validate :demo_mode_limit, if: proc{ |e| e.demo_mode_limit_email }
  validate :contract_signed, unless: -> { demo_mode? || financially_frozen? }

  validates :name, presence: true
  before_validation { self.name = name.gsub(/\s/, " ").strip unless name.nil? }

  validates :slug, presence: true, format: { without: /\s/ }
  validates :slug, format: { without: /\A\d+\z/ }
  validates_uniqueness_of_without_deleted :slug

  after_save :update_slug_history

  validates :website, format: URI::DEFAULT_PARSER.make_regexp(%w[http https]), if: -> { website.present? }

  validates :postal_code, zipcode: { country_code_attribute: :country, message: "is not valid" }, allow_blank: true

  validates :discord_guild_id, :discord_channel_id, uniqueness: { message: "is already linked to another organization. Please contact hcb@hackclub.com if this is unexpected." }, allow_nil: true

  validates :description, presence: true, if: -> { application.present? && (new_record? || description_changed?) }

  before_create { self.increase_account_id ||= "account_phqksuhybmwhepzeyjcb" }

  after_create :apply_plan_default_values

  before_update if: -> { demo_mode_changed?(to: false) } do
    self.activated_at = Time.now
  end

  before_validation do
    build_plan(type: fallback_plan_class) if plan.nil?
  end

  # Explanation: https://github.com/norman/friendly_id/blob/0500b488c5f0066951c92726ee8c3dcef9f98813/lib/friendly_id/reserved.rb#L13-L28
  after_validation :move_friendly_id_error_to_slug

  after_update :generate_stripe_card_designs, if: -> { attachment_changes["stripe_card_logo"].present? && stripe_card_logo.attached? && !Rails.env.test? }

  after_update_commit if: :is_public_previously_changed? do
    version = self.versions.where_object_changes(is_public:).last
    whodunnit = version&.whodunnit.present? ? User.find(version.whodunnit) : User.system_user

    if is_public
      EventMailer.with(event: self, whodunnit:).transparency_mode_enabled.deliver_later
    else
      EventMailer.with(event: self, whodunnit:).transparency_mode_disabled.deliver_later
    end
  end

  # We can't do this through a normal dependent: :destroy since ActiveRecord does not support deleting records through indirect has_many associations
  # https://github.com/rails/rails/commit/05bcb8cecc8573f28ad080839233b4bb9ace07be
  after_destroy_commit do
    organizer_positions.with_deleted.each do |position|
      position.organizer_position_deletion_requests.destroy_all
    end
  end

  comma do
    id
    created_at
    name
    revenue_fee
    country
    slug "URL" do |slug| "https://hcb.hackclub.com/#{slug}" end
    is_public "Transparent"
    raised_ytd_cents "Raised (YTD)" do |cents| Money.from_cents(cents).to_s end
    raised_last_year_cents "Raised (Last Year)" do |cents| Money.from_cents(cents).to_s end
    users "Active teenagers" do |users| users.active_teenager.distinct.count end
  end

  CUSTOM_SORT = Arel.sql(
    "CASE WHEN id = 183 THEN '1'"\
    "WHEN id = 999 THEN '2'     "\
    "WHEN id = 689 THEN '3'     "\
    "WHEN id = 636 THEN '4'     "\
    "WHEN id = 506 THEN '5'     "\
    "WHEN id = 4318 THEN '6'    "\
    "ELSE 'z' || name END ASC   "
  )

  enum :stripe_card_shipping_type, {
    standard: 0,
    express: 1,
    priority: 2,
  }

  enum :risk_level, {
    zero: 0,
    slight: 1,
    moderate: 2,
    high: 3,
  }, suffix: :risk_level

  include PublicActivity::Model
  tracked owner: proc{ |controller, record| controller&.current_user }, event_id: proc { |controller, record| record.id }, only: [:create]

  def admin_formatted_name
    "#{name} (#{id})"
  end

  def admin_dropdown_description
    "#{name} - #{id}#{" (DEMO)" if demo_mode?}"

    # Causing n+1 queries on admin pages with an event dropdown

    # badges = BADGES.map { |_, badge| send(badge[:qualifier]) ? badge[:emoji] : nil }.compact
    # desc += " [#{badges.join(' ')}]" if badges.any?

    # desc
  end

  # displayed on /negative_events. Sums the same items as Ledger#balance_cents.
  def self.negatives
    negative_ledgers = Ledger.where(primary: true, event_id: all.select(:id))
                             .joins(mappings: :ledger_item)
                             .where.not(ledger_items: { ct_count: 0, cpt_count: 0 })
                             .group(:event_id)
                             .having("SUM(ledger_items.amount_cents) < 0")

    where(id: negative_ledgers.select(:event_id)).preload(:ledger)
  end

  def emburse_department_path
    "https://app.emburse.com/budgets/#{emburse_department_id}"
  end

  def emburse_budget_limit
    # We want to count positive Emburse TXs that are either pending OR complete,
    # because pending TXs will silently switch to complete and the admin will not
    # be notified to update the Emburse budget for this event later when that happens.
    # See also PR #317.
    self.emburse_transactions.undeclined.where(emburse_card_uuid: nil).sum(:amount)
  end

  def emburse_balance
    completed_t = self.emburse_transactions.completed.sum(:amount)
    # We're including only pending charges on emburse_cards so organizers have a conservative estimate of their balance
    pending_t = self.emburse_transactions.pending.where("amount < 0").sum(:amount)
    completed_t + pending_t
  end

  # Repayments pay an expense back, so they come off both totals instead of
  # counting as revenue, matching Ledger#revenue_cents and #expenses_cents.
  def total_raised
    settled_incoming_balance_cents + fronted_incoming_balance_v2_cents - ledger.repayments_received_cents
  end

  def raised_ytd_cents
    ledger.revenue_cents(start_date: Time.current.beginning_of_year)
  end

  def raised_last_year_cents
    last_year = 1.year.ago
    ledger.revenue_cents(start_date: last_year.beginning_of_year, end_date: last_year.end_of_year)
  end

  def total_spent_cents
    (settled_outgoing_balance_cents + pending_outgoing_balance_v2_cents) * -1 - ledger.repayments_received_cents
  end

  def balance_v2_cents(start_date: nil, end_date: nil, legacy: false)
    end_date = end_date&.to_date&.end_of_day

    if legacy
      sum = settled_balance_cents(start_date:, end_date:)
      sum += pending_outgoing_balance_v2_cents(start_date:, end_date:)
      sum += fronted_incoming_balance_v2_cents(start_date:, end_date:)
      return sum
    end

    ledger.balance_cents(start_date:, end_date:)
  end

  # This calculates v2 cents of settled (Canonical Transactions)
  # @return [Integer] Balance in cents (v2 transaction engine)
  def settled_balance_cents(start_date: nil, end_date: nil)
    settled_incoming_balance_cents(start_date:, end_date:) + settled_outgoing_balance_cents(start_date:, end_date:)
  end

  # v2 cents (v2 transaction engine)
  def settled_incoming_balance_cents(start_date: nil, end_date: nil)
    ct = canonical_transactions.where("amount_cents > 0")

    ct = ct.where("date >= ?", start_date) if start_date
    ct = ct.where("date <= ?", end_date) if end_date

    ct.sum(:amount_cents)
  end

  # v2 cents (v2 transaction engine)
  def settled_outgoing_balance_cents(start_date: nil, end_date: nil)
    ct = canonical_transactions.where("amount_cents < 0")

    ct = ct.where("date >= ?", start_date) if start_date
    ct = ct.where("date <= ?", end_date) if end_date

    ct.sum(:amount_cents)
  end

  def fronted_incoming_balance_v2_cents(start_date: nil, end_date: nil)
    pts = canonical_pending_transactions.incoming.fronted.not_declined

    pts = pts.where("date >= ?", start_date) if start_date
    pts = pts.where("date <= ?", end_date) if end_date

    sum_fronted_amount(pts)
  end

  def pending_incoming_balance_v2_cents(start_date: nil, end_date: nil)
    cpt = canonical_pending_transactions.incoming.unsettled.not_fronted

    cpt = cpt.where("date >= ?", start_date) if start_date
    cpt = cpt.where("date <= ?", end_date) if end_date

    cpt.sum(:amount_cents)
  end

  def pending_outgoing_balance_v2_cents(start_date: nil, end_date: nil)
    cpt = canonical_pending_transactions.outgoing.unsettled

    cpt = cpt.where("date >= ?", start_date) if start_date
    cpt = cpt.where("date <= ?", end_date) if end_date

    cpt.sum(:amount_cents)
  end

  memo_wise def balance_available_v2_cents(legacy: false)
    if legacy
      fee_balance = fronted_fee_balance_v2_cents
      if fee_balance.positive?
        balance_v2_cents(legacy:) - fee_balance
      else # `fee_balance` is negative, indicating a fee credit
        balance_v2_cents(legacy:)
      end
    else
      ledger.available_balance_cents
    end
  end

  alias balance balance_v2_cents

  # used for events with a pending ledger, this is the amount of money available
  # that isn't being transferred out by upcoming/floating transactions such as
  # pending fees or checks awaiting deposit -tmb@hackclub
  alias balance_available balance_available_v2_cents
  alias available_balance balance_available


  # `fee_balance_v2_cents`, but it includes fees on fronted (unsettled) transactions to prevent overspending before fees are charged
  def fronted_fee_balance_v2_cents
    feed_fronted_pts = canonical_pending_transactions
                       .incoming
                       .fronted
                       .not_waived
                       .not_declined

    feed_fronted_balance = sum_fronted_amount(feed_fronted_pts)

    (fees.sum(:amount_cents_as_decimal) - total_fee_payments_v2_cents + (feed_fronted_balance * BigDecimal(revenue_fee))).ceil
  end

  # This intentionally does not include fees on fronted transactions to make sure they aren't actually charged
  def fee_balance_v2_cents
    @fee_balance_v2_cents ||= total_fees_v2_cents - total_fee_payments_v2_cents
  end

  alias fee_balance fee_balance_v2_cents

  def used_emburse?
    emburse_cards.any?
  end

  def hidden?
    hidden_at.present?
  end

  # Whether anyone can open this organization's pages, signed in or not: it's
  # transparent, approved and not in demo mode. Everyone else needs a role in
  # the organization. Keep in sync with the `publicly_visible` scope.
  def publicly_visible?
    is_public? && approved? && !demo_mode?
  end

  # Keep in sync with the `accepting_public_transfers` scope.
  def accepts_public_transfers?
    is_public? && !hidden? && !demo_mode? && !financially_frozen?
  end

  def ready_for_fee?
    last_fee_processed_at.nil? || last_fee_processed_at <= MIN_WAITING_TIME_BETWEEN_FEES.ago
  end

  def not_public? = !is_public?
  def can_enable_transparency? = eligible_for_transparency?
  def can_disable_transparency? = !forced_transparency?

  # What the organization can use, as the API names it.
  def api_features
    payments = plan.transfers_enabled? && payments_enabled?
    google_workspace = plan.google_workspace_enabled? && !demo_mode?

    {
      cards: approved? && plan.cards_enabled?,
      card_grants: plan.card_grants_enabled?,
      transfers: plan.transfers_enabled?,
      account_details: plan.account_number_enabled?,
      check_deposits: plan.check_deposits_enabled?,
      payments:,
      contractors: payments && plan.contractors_enabled? && contractors_enabled?,
      manual_payees: payments && Flipper.enabled?(:manual_payees_2026_08_05, self),
      documents: plan.documentation_enabled?,
      google_workspace:,
      google_workspace_signup: google_workspace && Flipper.enabled?(:google_workspace, self),
      donations: approved? && plan.donations_enabled?,
      invoices: approved? && plan.invoices_enabled?,
      reimbursements: plan.reimbursements_enabled?,
      sub_organizations: subevents_enabled?,
      member_sub_organization_creation: Flipper.enabled?(:member_subevent_creation, self),
    }
  end

  def total_fees_v2_cents(start_date: nil, end_date: nil)
    return @total_fees_v2_cents ||= fees.sum(:amount_cents_as_decimal).ceil unless start_date || end_date

    fees.where(created_at: start_date..end_date).sum(:amount_cents_as_decimal).ceil
  end

  def increase_account_number_id
    (increase_account_number || create_increase_account_number).increase_account_number_id
  end

  def organized_by_hack_clubbers?
    event_tags.where(name: EventTag::Tags::ORGANIZED_BY_HACK_CLUBBERS).exists?
  end

  def organized_by_teenagers?
    event_tags.where(name: [EventTag::Tags::ORGANIZED_BY_TEENAGERS, EventTag::Tags::ORGANIZED_BY_HACK_CLUBBERS]).exists?
  end

  def robotics_team?
    event_tags.where(name: EventTag::Tags::ROBOTICS_TEAM).exists?
  end

  def hackathon?
    event_tags.where(name: EventTag::Tags::HACKATHON).exists?
  end

  def category
    return "hack_club_hq" if plan.is_a?(Event::Plan::HackClubAffiliate)

    # Filtered in Ruby rather than SQL to use preloaded tags and prevent an N+1.
    tag_names = event_tags.map(&:name)
    CATEGORY_TAGS.find { |_category, tag| tag_names.include?(tag) }&.first || "nonprofit"
  end

  def tag_item_counts
    @tag_item_counts ||= Ledger::Item::Tag.where(tag_id: tags.select(:id)).group(:tag_id).count
  end

  def reload(**args)
    @total_fee_payments_v2_cents = nil
    @tag_item_counts = nil
    @assigned_donation_header_image_crop_attrs = nil
    super(**args)
  end

  def total_fee_payments_v2_cents
    @total_fee_payments_v2_cents ||=
      begin
        paid = canonical_transactions.includes(:fee).where(fee: { reason: "HACK CLUB FEE" }).sum(:amount_cents)
        in_transit = canonical_pending_transactions.bank_fee.unsettled.sum(:amount_cents)

        (paid + in_transit) * -1
      end
  end

  def color
    options = [
      "#ec3750",
      "#ff8c37",
      "#f1c40f",
      "#33d6a6",
      "#5bc0de",
      "#338eda",
      "#a633d6",
    ]

    options[hashid.codepoints.first % options.size]
  end

  def service_level
    return 1 if robotics_team?
    return 1 if organized_by_hack_clubbers?
    return 1 if organized_by_teenagers?
    return 1 if plan.is_a?(Event::Plan::HackClubAffiliate)
    return 1 if canonical_transactions.revenue.where("date >= ?", 1.year.ago).sum(:amount_cents) >= 50_000_00
    return 1 if balance_available_v2_cents > 50_000_00

    2
  end

  def revenue_fee
    configured = plan&.revenue_fee
    return configured if configured.present?

    Rails.error.unexpected("#{id} is missing a plan!")

    Event::Plan::FALLBACK_REVENUE_FEE
  end

  def generate_stripe_card_designs
    raise ArgumentError.new("This method requires a stripe_card_logo to be attached.") unless stripe_card_logo.attached?

    ActiveRecord::Base.transaction do
      stripe_card_personalization_designs.update(stale: true)
      stripe_card_logo.blob.open do |tempfile|
        converted = ImageProcessing::MiniMagick.source(tempfile.path).convert!("png")
        ::StripeCardService::PersonalizationDesign::Create.new(file: StringIO.new(converted.read), color: :black, event: self).run
        converted.rewind
        ::StripeCardService::PersonalizationDesign::Create.new(file: StringIO.new(converted.read), color: :white, event: self).run
      end
    end
  rescue Stripe::InvalidRequestError => e
    stripe_card_logo.delete
    raise Errors::InvalidStripeCardLogoError, e.message
  end

  def airtable_record
    ApplicationsTable.all(filter: "{HCB ID} = '#{id}'").first
  end

  def config
    super || create_config
  end

  def donation_page_available?
    donation_page_enabled && plan.donations_enabled? && !financially_frozen?
  end

  def public_reimbursement_page_available?
    public_reimbursement_page_enabled && plan.reimbursements_enabled? && !financially_frozen?
  end

  def short_name(length: MAX_SHORT_NAME_LENGTH)
    return name if length >= name.length

    self[:short_name] || name[0...length]
  end

  # How donations and invoice payments show up on bank and card statements,
  # e.g. "HCB* Hack Club".
  def statement_descriptor
    StripeService::StatementDescriptor.format(short_name, as: :full)
  end

  # A computed amount (always 100 or 500_00), so it can't hold an invalid
  # value. money-rails would otherwise validate it on every save, running the
  # wire_fee_waived? sum and a Flipper check just to see it's a number.
  monetize :minimum_wire_amount_cents, disable_validation: true

  # Organizations that have raised over $50,000 in the past year don't get
  # charged for the $25 per wire our partner bank charges us. Hack Club's own
  # projects are always charged, however much they've raised.
  def wire_fee_waived?
    return false if plan.is_a?(Event::Plan::HackClubAffiliate)

    canonical_transactions.where("amount_cents > 0").where("date >= ?", 1.year.ago).sum(:amount_cents) > 50_000_00
  end

  def minimum_wire_amount_cents
    return 100 if wire_fee_waived?
    return 100 if plan.exempt_from_wire_minimum?
    return 100 if Flipper.enabled?(:exempt_from_wire_minimum, self)

    return 500_00
  end

  # Whether the org gets Payments in place of Transfers. The flag's name predates
  # Contractors having its own. An org that has sent a payment or hired a
  # contractor keeps Payments after it leaves the rollout, so its pending
  # payments and contractors aren't stranded.
  def payments_enabled?
    Flipper.enabled?(:payments_contractors_refresh_2026_06_26, self) ||
      payments.exists? || payroll_positions.exists?
  end

  # Whether the org gets Contractors, which also needs Payments. An org that has
  # hired a contractor keeps it after leaving the rollout.
  def contractors_enabled?
    payments_enabled? &&
      (Flipper.enabled?(:contractors_2026_12_29, self) || payroll_positions.exists?)
  end

  def omit_stats?
    plan.omit_stats
  end

  validate do
    if id && id == parent_id
      errors.add(:parent, "can't be self-referential.")
    end
  end

  def eligible_for_transparency?
    !plan.is_a?(Event::Plan::SalaryAccount)
  end

  def forced_transparency?
    # `plan` is built by a later `before_validation` callback, so it can still
    # be nil the first time this runs on a new record.
    return false unless plan&.forces_transparency?

    parent&.is_public? || false
  end

  def eligible_for_indexing?
    eligible_for_transparency? && !risk_level.in?(%w[moderate high])
  end

  def sync_to_airtable
    # Sync stats to application's airtable record
    ApplicationsTable.all(filter: "{HCB ID} = \"#{self.id}\"").each do |app| # rubocop:disable Rails/FindEach
      app["Active Teens (last 30 days)"] = users.where(teenager: true).active.size
      app["HCB POC Email"] = point_of_contact.email

      # For Anish's TUB
      app["Referral New Signee Under 18"] = organizer_positions.includes(:user).where(is_signee: true, user: { teenager: true }).any?
      app["Referral Raised 25"] = total_raised > 25_00
      app["Referral Transparent"] = is_public
      app["Referral 2 Teen Members"] = organizer_positions.includes(:user).where(user: { teenager: true }).count > 2

      app.save
    end
  end

  def set_airtable_status(status)
    app = ApplicationsTable.all(filter: "{HCB ID} = \"#{id}\"").first

    return unless app.present?

    app["Status"] = status unless app["Status"] == "Onboarded"

    app.save
  end

  def active_teenagers
    users.active_teenager.count
  end

  def subevents_enabled?
    config.subevent_plan.present?
  end

  def organizer_contact_emails(only_managers: false, include_contact_email: true, &block)
    included_users = only_managers ? managers : users
    included_users = block.call(included_users) if block

    emails = included_users.map(&:email_address_with_name)
    emails << config.contact_email if include_contact_email && config.contact_email.present?

    emails
  end

  # The users a ledger's user filter offers, by name: the organization's
  # members, and anyone who authored an item on `ledgers`, so that someone who
  # has since left the team can still be filtered by.
  def ledger_users(ledgers: [ledger])
    author_ids = Ledger::Item
                 .where(id: Ledger::Mapping.where(ledger: ledgers).select(:ledger_item_id))
                 .where.not(author_id: nil)
                 .distinct
                 .select(:author_id)

    User.where("users.id IN (#{author_ids.to_sql} UNION #{users.select(:id).to_sql})")
        .order(Arel.sql("CONCAT(preferred_name, full_name) ASC"))
  end

  # The merchants the organization's cards have been charged at, most charged
  # first: one row per network id with its name and its number of ledger
  # items. Grouped in Postgres over the ledger's card charge items (the
  # organization's and its card grants'), every status included, so the list
  # matches what the ledger's merchant filter can match. Names come from
  # YellowPages, falling back to what Stripe called the merchant on one of its
  # charges. limit applies in SQL, so only the merchants returned get named.
  def merchants(limit: nil)
    rows = BreakdownEngine.card_charge_items(self, statuses: nil, include_card_grants: true)
                          .group("card_charges.merchant_network_id")
                          .order(Arel.sql("COUNT(*) DESC"), "card_charges.merchant_network_id")
                          .limit(limit)
                          .pluck("card_charges.merchant_network_id", Arel.sql("COUNT(*)"), Arel.sql("MAX(card_charges.id)"))

    names = rows.to_h { |network_id, _, _| [network_id, YellowPages::Merchant.lookup(network_id:).name] }
    unknown_charge_ids = rows.filter_map { |network_id, _, charge_id| charge_id if names[network_id].blank? }
    charges = CardCharge.includes(:raw_stripe_transactions, :raw_pending_stripe_transaction).where(id: unknown_charge_ids).index_by(&:id)

    rows.map do |network_id, count, charge_id|
      { id: network_id, name: names[network_id].presence || charges[charge_id]&.stripe_merchant_name || network_id, count: }
    end
  end

  # The name `merchants` would give one network id, or nil when YellowPages
  # doesn't know it and no charge at it is on the ledger.
  def merchant_name(network_id)
    name = YellowPages::Merchant.lookup(network_id:).name
    return name if name.present?

    charge_id = BreakdownEngine.card_charge_items(self, statuses: nil, include_card_grants: true).where(card_charges: { merchant_network_id: network_id }).pick("card_charges.id")
    CardCharge.find(charge_id).stripe_merchant_name if charge_id
  end

  def point_of_contact_history
    @point_of_contact_history ||= begin
      old_ids = versions.where_attribute_changes(:point_of_contact_id).filter_map { |v| v.object_changes["point_of_contact_id"]&.first }
      users_by_id = User.where(id: old_ids).index_by(&:id)
      users_by_id.values_at(*old_ids).compact
    end
  end

  def has_discord_guild?
    discord_guild_id.present?
  end

  def valid_scoped_tags
    scoped_tags.where(parent_event_id: parent_id)
  end

  def to_combobox_display
    name
  end

  def onboarding_scheduling_link
    return unless point_of_contact.present?

    Rails.cache.fetch("scheduling_link_#{point_of_contact.id}", expires_in: 5.minutes) do
      begin
        OnboardersTable.all(filter: "{HCB ID} = #{point_of_contact.id}").first&.[]("Scheduling Link")
      rescue
        nil
      end
    end
  end

  def contracts_pending_on_hcb
    contracts.sent.select { |c| c.parties.not_hcb.all?(&:signed?) }
  end

  # The oldest contract standing between this organization and activation, if
  # any. An organization can have more than one open at a time, since contracts
  # hang off individual signee invites rather than off the organization.
  def contract_pending_signature
    contracts.not_voided.where.not(aasm_state: :signed).first
  end

  private

  def reset_donation_header_image_crop
    assigned = @assigned_donation_header_image_crop_attrs || Set.new
    DONATION_HEADER_IMAGE_CROP_DEFAULTS.each do |attr, default|
      next if assigned.include?(attr) || attribute_changed?(attr)

      self[attr] = default
    end
  end

  def clear_assigned_donation_header_image_crop_attrs
    @assigned_donation_header_image_crop_attrs = nil
  end

  def point_of_contact_is_admin
    return unless point_of_contact_changed?
    return unless point_of_contact
    return if point_of_contact&.admin_override_pretend?

    errors.add(:point_of_contact, "must be an admin")
  end

  def update_slug_history
    if slug_previously_changed?
      slugs.create(slug:)
    end
  end

  def demo_mode_limit
    return if can_open_demo_mode? demo_mode_limit_email

    errors.add(:demo_mode, "limit reached for user")
  end

  def contract_signed
    return if contracts.signed.any? || contracts.none? || !plan.contract_required? || Rails.env.development?

    errors.add(:base, "Missing a contract signee, non-demo mode organizations must have a contract signee.")
  end

  def sum_fronted_amount(pts)
    pt_sum_by_hcb_code = pts.group(:hcb_code).sum(:amount_cents)
    hcb_codes = pt_sum_by_hcb_code.keys

    ct_sum_by_hcb_code = canonical_transactions.where(hcb_code: hcb_codes)
                                               .group(:hcb_code)
                                               .sum(:amount_cents)

    pt_sum_by_hcb_code.reduce 0 do |sum, (hcb_code, pt_sum)|
      sum + [pt_sum - (ct_sum_by_hcb_code[hcb_code] || 0), 0].max
    end
  end

  # Files aren't columns, so `watch` can't name them
  def api_event_worthy_change?
    super || attachment_changes.keys.intersect?(API_FILES)
  end

  def move_friendly_id_error_to_slug
    errors.add :slug, *errors.delete(:friendly_id) if errors[:friendly_id].present?
  end

  def enforce_transparency_eligibility
    unless eligible_for_transparency?
      self.is_public = false
      self.is_indexable = false
    end

    if forced_transparency?
      self.is_public = true
    end

    unless eligible_for_indexing?
      self.is_indexable = false
    end
  end

  def apply_plan_default_values
    return if plan&.default_values.blank?

    update!(plan.default_values)
  end

  def parent_id_is_acyclical
    return unless parent_id.present? && parent_id_changed?

    current_event = self
    visited_event_ids = Set.new

    visited_event_ids << id if id.present?

    outcome = 1.upto(MAX_PARENT_DEPTH) do
      if current_event.parent
        if visited_event_ids.add?(current_event.parent_id)
          current_event = current_event.parent
          next
        else
          errors.add(:parent, "is cyclical")
          break :halted
        end
      else
        break :halted
      end
    end

    if outcome != :halted
      errors.add(:parent, "max depth exceeded")
    end
  end

  def fallback_plan_class
    if parent
      if parent.config&.subevent_plan.present?
        return parent.config.subevent_plan.constantize
      end

      if parent.plan
        return parent.plan.class
      end
    end

    Event::Plan::Standard
  end

end
