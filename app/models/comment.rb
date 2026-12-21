# frozen_string_literal: true

# == Schema Information
#
# Table name: comments
#
#  id                 :bigint           not null, primary key
#  action             :integer          default(0), not null
#  admin_only         :boolean          default(FALSE), not null
#  content_ciphertext :text
#  deleted_at         :datetime
#  has_untracked_edit :boolean          default(FALSE), not null
#  idempotency_key    :string
#  created_at         :datetime         not null
#  updated_at         :datetime         not null
#  commentable_id     :bigint
#  commentable_type   :string
#  user_id            :bigint
#
# Indexes
#
#  index_comments_on_commentable_type_and_commentable_id  (commentable_type,commentable_id)
#  index_comments_on_updated_at                           (updated_at)
#  index_comments_on_user_id                              (user_id)
#  index_comments_on_user_id_and_idempotency_key          (user_id,idempotency_key) UNIQUE WHERE (idempotency_key IS NOT NULL)
#
class Comment < ApplicationRecord
  include Hashid::Rails
  hashid_config salt: ""

  include PublicIdentifiable

  set_public_id_prefix :cmt

  belongs_to :commentable, polymorphic: true, touch: true
  belongs_to :user

  has_one_attached :file
  validates :file, size: { less_than_or_equal_to: 50.megabytes }, if: -> { attachment_changes["file"].present? }

  has_paper_trail skip: [:content] # ciphertext columns will still be tracked
  has_encrypted :content
  acts_as_paranoid

  has_many :reactions, dependent: :destroy

  validates :user, presence: true
  validates :content, presence: true, unless: :has_attached_file?
  validates :idempotency_key, length: { maximum: 255 }

  validate :commentable_includes_concern

  scope :admin_only, -> { where(admin_only: true) }
  scope :not_admin_only, -> { where(admin_only: false) }
  scope :by_admin, -> { joins(:user).merge(User.admin.where(pretend_is_not_admin: false)) }
  scope :edited, -> { joins(:versions).where("has_untracked_edit IS TRUE OR versions.event = 'update' OR versions.event = 'destroy'") }

  enum :action, {
    commented: 0,
    changes_requested: 1, # used by reimbursements
    rejected_transfer: 2
  }

  include PublicActivity::Model
  tracked owner: proc{ |controller, record| controller&.current_user || record&.user }, event_id: proc { |controller, record| record.admin_only? ? nil : Comment.activity_event_for(record.commentable)&.id }, only: [:create, :update, :destroy]

  # The event a comment's activity is filed under. A ledger item's is its
  # primary ledger's owner.
  def self.activity_event_for(commentable)
    return commentable.primary_ledger&.event || commentable.primary_ledger&.card_grant&.event if commentable.is_a?(Ledger::Item)

    commentable.try(:event)
  end

  after_create_commit :send_notification_email

  broadcasts_refreshes_to ->(comment) { [comment.commentable, :comments] } unless Rails.env.test?

  def edited?
    has_untracked_edit? or
      versions.any? { |version| %w[update destroy].include?(version.event) && version.object_changes.present? }
    # we're doing this without SQL because versions is pre-loaded. - @sampoder
  end

  def has_attached_file?
    file.attached?
  end

  def reactions_by_emoji
    return reactions.sort_by(&:created_at).group_by(&:emoji) if reactions.loaded?

    reactions.includes(:reactor)
             .order(created_at: :asc)
             .group_by(&:emoji)
  end

  def reacted_by(emoji, grouped_reactions = reactions_by_emoji)
    max_users = 5
    user_names = grouped_reactions[emoji]&.map { |reaction| reaction.reactor.name } || []
    user_names.count > max_users ? "#{user_names.first(max_users).join(", ")} +#{user_names.count - max_users} more" : user_names.to_sentence
  end

  def action_text
    return "requested changes" if changes_requested?

    return "rejected this transfer and commented" if rejected_transfer?

    return "commented"
  end

  def shared?
    commentable_type.in?(%w[Disbursement Payment])
  end

  # This regex was stolen from URI::MailTo::EMAIL_REGEXP
  USER_MENTION_REGEX = /@([a-zA-Z0-9.!\#$%&'*+\/=?^_`{|}~-]+@[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?(?:\.[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?)*)/

  def mentioned_users
    emails = content.scan(USER_MENTION_REGEX).flatten
    User.where(email: emails)
  end

  # The comment this one repeated, when #save_unless_duplicate found one.
  attr_reader :duplicate_of

  # Comment forms carry an idempotency key, so a form submitted twice (a double
  # click, Ctrl+Enter plus a click) sends the same key both times. The unique
  # index on it lets only the first save; this saves the comment, or finds the
  # one its author already posted with that key. Returns true either way, and
  # false if the comment is invalid, like #save.
  def save_unless_duplicate
    # A savepoint, so a rejected insert doesn't abort a surrounding transaction
    transaction(requires_new: true) { save }
  rescue ActiveRecord::RecordNotUnique
    @duplicate_of = Comment.with_deleted.find_by(user_id:, idempotency_key:) if idempotency_key.present?
    raise if @duplicate_of.nil?

    true
  end

  private

  def commentable_includes_concern
    unless commentable.class.included_modules.include?(Commentable)
      errors.add(:commentable_type, "is not commentable")
    end
  end

  def send_notification_email
    CommentMailer.with(comment: self).notification.deliver_later
  end

end
