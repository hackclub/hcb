# frozen_string_literal: true

class CommentPolicy < ApplicationPolicy
  # Signed-out visitors see no comments.
  relation_scope do |relation|
    if staff?(:read)
      relation.all
    elsif user
      relation.not_admin_only
    else
      relation.none
    end
  end

  def new? = staff?(:read) || teammember?

  def create?
    return false if record.admin_only && !staff?(:read)

    staff?(:read) || teammember?
  end

  def update?
    return false if record.admin_only && !staff?(:read)

    staff?(:write) || (record.user == user && teammember?) || (staff?(:read) && record.user == user)
  end

  def edit? = update?
  def set_admin_only? = staff?(:read)
  def react? = show?
  def show? = staff?(:read) || (teammember? && !record.admin_only)
  def destroy? = staff?(:write) || (record.user == user && teammember?) || (staff?(:read) && record.user == user)

  # A member shut out of an organization for not enabling two-factor
  # authentication can't take part in its comments either.
  def teammember?
    return false unless users.include?(user)

    commentable = record.commentable
    events = commentable.respond_to?(:events) ? commentable.events : [Comment.activity_event_for(commentable)].compact
    events.none? { |event| event.two_factor_authentication_overdue_for?(user) }
  end

  # Everyone who can see the comment's thread.
  def users
    return @users if defined?(@users)

    user_list = []

    if record.commentable.respond_to?(:events)
      user_list = record.commentable.events.collect(&:ancestor_users).flatten
    elsif record.commentable.is_a?(Reimbursement::Report)
      user_list = [record.commentable.user]
      unless record.commentable.event&.users&.empty?
        user_list += record.commentable.event&.users || [] # event&.users can be nil (event-less reports)
        user_list += record.commentable.event&.ancestor_users || []
      end
    elsif record.commentable.is_a?(Event)
      user_list = []
    elsif record.commentable.is_a?(Ledger::Item)
      # Same reach as an HcbCode: the item's event and its parent organizations
      ledger = record.commentable.primary_ledger
      event = ledger&.event || ledger&.card_grant&.event
      user_list = event&.ancestor_users.to_a || []
    else
      user_list = record.commentable.event.users
    end

    if record.commentable.is_a?(Payment)
      user_list += record.commentable.legal_entity&.users || []
    end

    if record.commentable.respond_to?(:author) && record.commentable.author.present?
      user_list += [record.commentable.author]
    end

    @users = user_list
  end

end
