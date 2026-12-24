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

  it "bounces a reply from a user without access to the conversation, and tells them" do
    other = create(:user)
    mail = Mail.new do |m|
      m.from other.email
      m.to address
      m.body "hello"
    end

    expect { expect(process(mail)).to have_bounced }.not_to(change { commentable.comments.count })
    perform_enqueued_jobs

    expect(ActionMailer::Base.deliveries.last).to have_attributes(to: [other.email], subject: "Unknown comment")
  end

  describe "replies on an organization's records" do
    let(:organizer) { create(:user) }
    let(:event) { create(:event, organizers: [organizer]) }
    let(:auditor) { create(:user, :make_auditor) }

    def reply_to(comment, from:)
      process(Mail.new do |m|
        m.from from.email
        m.to "comments+#{comment.public_id}@hcb.hackclub.com"
        m.body "My reply"
      end)
    end

    shared_examples "a thread that keeps admin-only comments to staff" do
      it "bounces an organizer's reply to an admin-only comment" do
        comment = create(:comment, commentable:, user: auditor, admin_only: true)

        expect { expect(reply_to(comment, from: organizer)).to have_bounced }
          .to have_enqueued_mail(CommentMailer, :bounce_missing_comment)
        expect(commentable.comments.where(user: organizer)).to be_empty
      end

      it "posts an organizer's reply to a comment everyone can see" do
        comment = create(:comment, commentable:, user: auditor)

        expect(reply_to(comment, from: organizer)).to have_been_delivered
        expect(commentable.comments.last).to have_attributes(user: organizer, content: "My reply", admin_only: false)
      end

      it "posts an auditor's reply to an admin-only comment as admin-only" do
        comment = create(:comment, commentable:, user: create(:user, :make_admin), admin_only: true)

        expect(reply_to(comment, from: auditor)).to have_been_delivered
        expect(commentable.comments.last).to have_attributes(user: auditor, content: "My reply", admin_only: true)
      end
    end

    context "on a ledger item" do
      let(:commentable) { create(:ledger_item).tap { |item| create(:ledger_mapping, :on_primary, ledger: event.ledger, ledger_item: item) } }

      it_behaves_like "a thread that keeps admin-only comments to staff"
    end

    context "on a transfer, in the thread both organizations share" do
      let(:commentable) { create(:disbursement, event:) }

      it_behaves_like "a thread that keeps admin-only comments to staff"
    end

    context "on a reimbursement report" do
      let(:commentable) { create(:reimbursement_report, event:) }

      it_behaves_like "a thread that keeps admin-only comments to staff"
    end
  end
end
