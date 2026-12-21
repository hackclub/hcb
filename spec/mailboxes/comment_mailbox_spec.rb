# frozen_string_literal: true

require "rails_helper"

RSpec.describe CommentMailbox, type: :mailbox do
  include ActionMailbox::TestHelper

  let_it_be(:user) { create(:user, access_level: :admin) }
  let_it_be(:commentable) { create(:user) }
  let_it_be(:comment) { create(:comment, commentable:, user:) }
  let(:address) { "comments+#{comment.public_id}@hcb.hackclub.com" }

  def process(mail)
    create_inbound_email_from_source(mail.to_s, status: :processing).tap(&:route)
  end

  it "routes email to mailbox" do
    expect(CommentMailbox).to receive_inbound_email(to: address)
  end

  it "creates a comment from a plain text reply" do
    mail = Mail.new do |m|
      m.from user.email
      m.to address
      m.body "Looks good to me\n\nOn Mon, someone wrote:\n> original"
    end

    expect { process(mail) }.to change { commentable.comments.count }.by(1)
    expect(commentable.comments.last).to have_attributes(user:, content: "Looks good to me")
  end

  it "creates a comment from an HTML-only reply" do
    mail = Mail.new do |m|
      m.from user.email
      m.to address
      m.html_part do |p|
        p.content_type "text/html; charset=UTF-8"
        p.body "<div dir=\"ltr\">Looks good to me</div><div class=\"gmail_quote\"><blockquote>original</blockquote></div>"
      end
    end

    mail_processed = nil
    expect { mail_processed = process(mail) }.to change { commentable.comments.count }.by(1)
    expect(mail_processed).to have_been_delivered
    expect(commentable.comments.last.content).to include("Looks good to me")
  end

  it "bounces a reply from a user without access to the conversation" do
    other = create(:user)
    mail = Mail.new do |m|
      m.from other.email
      m.to address
      m.body "hello"
    end

    expect { expect(process(mail)).to have_bounced }.not_to(change { commentable.comments.count })
  end
end
