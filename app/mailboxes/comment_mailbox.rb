# frozen_string_literal: true

require "email_reply_parser"

class CommentMailbox < ApplicationMailbox
  # mail --> Mail object, this actual email
  # inbound_email => ActionMailbox::InboundEmail record --> the active storage record

  include HasAttachments

  before_processing :set_user
  before_processing :set_comment
  before_processing :set_commentable
  before_processing do
    set_attachments(include_body: false)
  end

  def process
    return unless @user
    return bounce_missing_comment unless @comment && @commentable && ensure_permissions?

    comment = @commentable.comments.build({
                                            content: reply_content,
                                            file: @attachments&.first,
                                            admin_only: @comment.admin_only,
                                            user: @user
                                          })

    comment.save
  end

  private

  # Some clients reply with only an HTML part, so fall back to its text
  # before giving up; EmailReplyParser can't take nil.
  def reply_content
    content = text || html && Loofah.html5_fragment(html).to_text || body
    return if content.blank?

    EmailReplyParser.parse_reply(content).encode("utf-8", invalid: :replace, undef: :replace)
  end

  def set_comment
    comment_public_id = mail.to.first.match(/\+(.*)@/i).captures.first
    @comment = Comment.find_by_public_id(comment_public_id)
  end

  def set_commentable
    @commentable = @comment&.commentable
  end

  def set_user
    @user = User.find_by(email: mail.from[0])
  end

  def ensure_permissions?
    return false if @comment.nil?

    # The reply goes on the same record with the same admin_only, so whoever
    # could create the comment being replied to can create the reply.
    Authz.for(@user).allowed_to?(:create?, @comment)
  end

  def bounce_missing_comment
    bounce_with CommentMailer.with(mail: inbound_email).bounce_missing_comment
  end

end
