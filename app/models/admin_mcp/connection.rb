# frozen_string_literal: true

# == Schema Information
#
# Table name: admin_mcp_connections
#
#  id                   :bigint           not null, primary key
#  action_rules         :jsonb            not null
#  disconnected_at      :datetime
#  last_used_at         :datetime
#  name                 :string           not null
#  pretend_is_not_admin :boolean          default(FALSE), not null
#  record_limits        :jsonb            not null
#  created_at           :datetime         not null
#  updated_at           :datetime         not null
#  application_id       :bigint           not null
#  user_id              :bigint           not null
#
# Indexes
#
#  index_admin_mcp_connections_active             (user_id,application_id) UNIQUE WHERE (disconnected_at IS NULL)
#  index_admin_mcp_connections_on_application_id  (application_id)
#  index_admin_mcp_connections_on_user_id         (user_id)
#
# Foreign Keys
#
#  fk_rails_...  (application_id => oauth_applications.id)
#  fk_rails_...  (user_id => users.id)
#
module AdminMcp
  # One agent, connected by one person. Everything it may do is decided from
  # here: whose access it has, whether it's pretending not to be an admin, which
  # records it's limited to and how each kind of action is treated.
  #
  # Only the web pages change these settings. No tool can.
  class Connection < ApplicationRecord
    has_paper_trail

    belongs_to :user
    belongs_to :application, class_name: "Doorkeeper::Application"
    has_many :submissions, class_name: "AdminMcp::Submission", inverse_of: :connection
    has_many :actions, through: :submissions, source: :actions
    has_many :calls, class_name: "AdminMcp::Call", inverse_of: :connection
    has_many :disclosures, class_name: "AdminMcp::Disclosure", inverse_of: :connection

    scope :active, -> { where(disconnected_at: nil) }

    RULES = %w[approval blocked].freeze # anything else is HCB's default (A2)
    LIMITS = %w[organizations card_grants contracts].freeze

    validates :name, presence: true
    validate :rules_only_tighten
    validate :limits_are_ids

    # The connection a token belongs to. The first request after signing in
    # makes it. Someone reconnecting an agent keeps the limits they'd set.
    def self.for_token!(token)
      active.find_by(user_id: token.user_id, application_id: token.application_id) || begin
        previous = where(user_id: token.user_id, application_id: token.application_id).order(:id).last
        create!(
          user: token.user,
          application: token.application,
          name: token.application.name,
          **(previous&.slice(:pretend_is_not_admin, :action_rules, :record_limits) || {})
        )
      end
    rescue ActiveRecord::RecordNotUnique
      retry
    end

    # The person as this agent sees them. A separate copy: pretending for the
    # agent mustn't change what the person themselves can do in HCB.
    def effective_user
      @effective_user ||= User.find(user_id).tap do |copy|
        copy.pretend_is_not_admin = true if pretend_is_not_admin?
        copy.readonly!
      end
    end

    # The same agent with nothing shared with it, for dashboards. Never saved.
    def without_disclosures
      self.class.new(user_id:, application_id:, name:, pretend_is_not_admin:, record_limits:).tap(&:readonly!)
    end

    def rule_for(kind) = action_rules[kind.to_s]

    # Ids this agent is limited to, or nil when it isn't limited.
    def limits
      record_limits.slice(*LIMITS).transform_values { |ids| Array(ids).map(&:to_i) }.reject { |_, ids| ids.empty? }.presence
    end

    def active? = disconnected_at.nil?

    # A14: stops new requests, and cancels the ones waiting, at once.
    def disconnect!
      transaction do
        lock!
        update!(disconnected_at: Time.current)
        ApiToken.where(user_id:, application_id:, revoked_at: nil).find_each(&:revoke)
        Doorkeeper::AccessGrant.where(resource_owner_id: user_id, application_id:, revoked_at: nil).find_each(&:revoke)
        submissions.waiting.find_each { |submission| submission.cancel!("The agent was disconnected") }
        disclosures.where(expires_at: Time.current..).update_all(expires_at: Time.current)
      end
    end

    private

    def rules_only_tighten
      unknown = action_rules.values.uniq - RULES
      errors.add(:action_rules, "can only require approval or block") if unknown.any?
    end

    def limits_are_ids
      errors.add(:record_limits, "has an unknown kind of record") if (record_limits.keys - LIMITS).any?
      errors.add(:record_limits, "must be ids") unless record_limits.values.flatten.all? { |id| id.to_s.match?(/\A\d+\z/) }
    end

  end
end
