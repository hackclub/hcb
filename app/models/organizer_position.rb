# frozen_string_literal: true

# == Schema Information
#
# Table name: organizer_positions
#
#  id                             :bigint           not null, primary key
#  deleted_at                     :datetime
#  first_time                     :boolean          default(TRUE)
#  is_signee                      :boolean          default(FALSE)
#  role                           :integer          default(100), not null
#  sort_index                     :integer
#  created_at                     :datetime         not null
#  updated_at                     :datetime         not null
#  event_id                       :bigint           not null
#  fiscal_sponsorship_contract_id :bigint
#  user_id                        :bigint           not null
#
# Indexes
#
#  index_organizer_positions_on_event_id                        (event_id)
#  index_organizer_positions_on_fiscal_sponsorship_contract_id  (fiscal_sponsorship_contract_id)
#  index_organizer_positions_on_updated_at                      (updated_at)
#  index_organizer_positions_on_user_id                         (user_id)
#
# Foreign Keys
#
#  fk_rails_...  (event_id => events.id)
#  fk_rails_...  (fiscal_sponsorship_contract_id => contracts.id)
#  fk_rails_...  (user_id => users.id)
#
class OrganizerPosition < ApplicationRecord
  acts_as_paranoid
  has_paper_trail
  include OrganizerPosition::HasRole
  include OrganizerPosition::HasSpending

  include Hashid::Rails

  include PublicIdentifiable
  set_public_id_prefix :opn

  scope :not_hidden, -> { where(event: { hidden_at: nil }) }

  belongs_to :user
  belongs_to :event
  belongs_to :fiscal_sponsorship_contract, optional: true, class_name: "Contract"

  has_one :organizer_position_invite, required: true
  has_many :organizer_position_deletion_requests
  has_many :tours, as: :tourable, dependent: :destroy
  has_many :reimbursement_reviewer_opt_ins, class_name: "Event::ReimbursementReviewer::OptIn", dependent: :destroy

  validates :user, uniqueness: { scope: :event, conditions: -> { where(deleted_at: nil) } }
  validate :user_must_be_verified, on: :create
  validate :fs_contract_is_proper_type, if: -> { fiscal_sponsorship_contract_changed? }

  delegate :initial?, to: :organizer_position_invite, allow_nil: true
  has_many :stripe_cards, ->(organizer_position) { where event_id: organizer_position.event.id }, through: :user

  alias_attribute :signee, :is_signee

  after_create_commit :autofollow_event

  after_update :remove_payroll_managers, if: -> { role_previously_changed?(from: :manager) }
  after_destroy :remove_payroll_managers
  after_save -> { Current.role_at_least_cache = nil }
  after_destroy -> { Current.role_at_least_cache = nil }
  after_create :opt_in_to_reimbursement_reviews, if: :manager?
  after_update :opt_in_to_reimbursement_reviews, if: -> { role_previously_changed?(to: :manager) }
  after_update :opt_out_of_reimbursement_reviews, if: -> { role_previously_changed?(from: :manager) }

  # Set by whoever changes the role, so the cards frozen below are credited
  # to them in the activity feed instead of HCB.
  attr_accessor :role_changed_by

  before_save -> { stripe_cards.active.find_each { |card| card.freeze!(frozen_by: role_changed_by || User.system_user) } }, if: -> { will_save_change_to_role?(to: :reader) }
  # Clear it so a later save on the same instance doesn't credit them again
  after_save -> { self.role_changed_by = nil }

  # Soft deleting runs the destroy callbacks, so PaperTrail records a
  # `destroy` version whose whodunnit is the user who removed this position,
  # whether or not an OrganizerPositionDeletionRequest was involved. Removals
  # from jobs and the console have no whodunnit.
  def removed_by
    return nil unless deleted?

    User.find_by(id: versions.where(event: "destroy").last&.whodunnit)
  end

  def tourable_options
    {
      demo: event.demo_mode?,
      initial: initial?
    }
  end

  def self.role_at_least?(user, event, role)
    return false unless user.present? && event.present? && role.present?
    return true if user.admin?

    role_name = role.to_s
    cache = (Current.role_at_least_cache ||= {})
    parent_key = event.has_attribute?(:parent_id) ? event.parent_id : :unloaded
    cache_key = [user.id, event.id, parent_key, role_name]
    return cache[cache_key] if cache.key?(cache_key)

    result =
      case role_name
      when "reader"
        event.ancestor_organizer_positions.reader_access.where(user:).exists?
      when "member"
        # Only check direct organizer positions, unless the user is a manager of an ancestor
        event.organizer_positions.member_access.where(user:).exists? || event.ancestor_organizer_positions.manager_access.where(user:).exists?
      when "manager"
        event.ancestor_organizer_positions.manager_access.where(user:).exists?
      else
        false
      end

    cache[cache_key] = result
  end

  private

  def fs_contract_is_proper_type
    if fiscal_sponsorship_contract.present? && !fiscal_sponsorship_contract.is_a?(::Contract::FiscalSponsorship)
      errors.add(:fiscal_sponsorship_contract, "must be of type Contract::FiscalSponsorship")
    end
  end

  def autofollow_event
    if event.announcements.any? && !event.followers.include?(user:)
      event.event_follows.create!(user:)
    end

  rescue ActiveRecord::RecordNotUnique
    # Do nothing. The user already follows this event.
  end

  def user_must_be_verified
    if user&.unverified?
      errors.add(:user, "must verify their email before becoming an organizer")
    end
  end

  # Managers review their own organization's reimbursement reports unless
  # they opt out in its settings
  def opt_in_to_reimbursement_reviews
    reimbursement_reviewer_opt_ins.find_or_create_by!(event:)
  end

  def opt_out_of_reimbursement_reviews
    reimbursement_reviewer_opt_ins.destroy_all
  end

  def remove_payroll_managers
    user.managing_payroll_positions.joins(:payee).where(payee: { event: }).find_each do |position|
      position.update!(manager: nil)
    end
  end

end
