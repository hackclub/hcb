# frozen_string_literal: true

module Commentable
  extend ActiveSupport::Concern
  included do
    has_many :comments, -> { order(:created_at) }, as: :commentable, inverse_of: :commentable
  end

  def comment_recipients_for(comment)
    []
  end

  def comment_mailer_subject
    "New comment from HCB"
  end

  def comment_mentionable(current_user: nil)
    []
  end

  # Override in models that share comments with another commentable
  def shared_commentable
    nil
  end

  def shared_commentable?
    shared_commentable.present?
  end

  # Everything shown on this record's page
  def all_comments
    Comment.where(commentable: [self, shared_commentable].compact).order(:created_at)
  end

  private

  # Who to email about `comment`, going by their notification settings.
  #
  # `involved` are the people in the thread. They hear about it unless they
  # turned off "comment.my_threads". With `notify_team`, so does everyone on
  # the teams of `events` who has "comment.all_threads" on, in the thread or not.
  #
  # `events` are the organizations the thread belongs to. Someone on one of
  # their teams gets what they chose for that organization; anyone else (the
  # submitter of a reimbursement report, say) gets their defaults.
  def comment_recipients(comment, involved:, events: [], notify_team: false)
    events = events.compact.uniq
    involved = involved.compact.uniq
    teams = events.index_with { |event| event.users.to_a }
    teammates = notify_team ? teams.values.flatten.uniq : []

    preferences = Notification::Preferences.new(involved | teammates, events:)
    notify = lambda do |user, type|
      own_events = events.select { |event| teams[event].include?(user) }
      next preferences.notify?(user, type) if own_events.empty?

      own_events.any? { |event| preferences.notify?(user, type, event:) }
    end

    users = (involved | teammates).select do |user|
      (involved.include?(user) && notify.call(user, "comment.my_threads")) ||
        (teammates.include?(user) && notify.call(user, "comment.all_threads"))
    end
    # Admin-only comments stay between HCB staff
    users = users.select(&:auditor?) if comment.admin_only?

    users.excluding(comment.user).map(&:email_address_with_name)
  end
end
