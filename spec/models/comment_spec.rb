# frozen_string_literal: true

require "rails_helper"

RSpec.describe Comment, type: :model, versioning: true do
  let(:event) { create(:event) }
  let(:comment) { create(:comment, commentable: event) }

  it "is valid" do
    expect(comment).to be_valid
  end

  it "uses PaperTrail versioning in tests" do
    expect(described_class.new).to be_versioned
    expect(comment).to be_versioned
  end

  it "is versioned by PaperTrail on edit" do
    expect(comment.versions.size).to eq(1)
    comment.update(content: "Edited content")
    expect(comment.versions.size).to eq(2)
  end

  describe "activity" do
    it "is filed under the ledger item's event" do
      event = create(:event)
      item = create(:ledger_item)
      create(:ledger_mapping, :on_primary, ledger: event.ledger, ledger_item: item)

      comment = PublicActivity.with_tracking { create(:comment, commentable: item) }

      expect(PublicActivity::Activity.find_by(trackable: comment).event_id).to eq(event.id)
    end
  end

  describe "#shared?" do
    it "returns true when commentable is a Disbursement" do
      disbursement = create(:disbursement)
      comment = create(:comment, commentable: disbursement)

      expect(comment.shared?).to be true
    end

    it "returns true when commentable is a Payment" do
      expect(described_class.new(commentable_type: "Payment").shared?).to be true
    end

    it "returns false when commentable is an HcbCode" do
      hcb_code = create(:hcb_code)
      comment = create(:comment, commentable: hcb_code)

      expect(comment.shared?).to be false
    end

    it "returns false when commentable is an Event" do
      comment = create(:comment, commentable: event)

      expect(comment.shared?).to be false
    end
  end

  context "when missing content" do
    before do
      comment.content = ""
    end

    it "is not valid" do
      expect(comment).not_to be_valid
    end

    context "has attachment" do
      before do
        comment.file.attach(
          io: File.open(Rails.root.join("spec/fixtures/files/attachment1.txt")),
          filename: "attachment1.txt",
          content_type: "text/plain"
        )
      end

      it "is valid" do
        expect(comment).to be_valid
      end
    end
  end

  describe "#save_unless_duplicate" do
    let(:user) { create(:user) }

    def build_comment(**attrs)
      event.comments.build(user:, content: "Glad you were able to join us in Seattle!", **attrs)
    end

    def attach(comment, path)
      comment.file.attach(
        io: File.open(Rails.root.join("spec/fixtures/files", path)),
        filename: path,
        content_type: "application/octet-stream"
      )
    end

    it "saves a new comment" do
      comment = build_comment

      expect(comment.save_unless_duplicate).to be true
      expect(comment).to be_persisted
      expect(comment.duplicate_of).to be_nil
    end

    it "doesn't save the same comment twice" do
      original = build_comment
      original.save_unless_duplicate

      resubmission = build_comment
      expect { expect(resubmission.save_unless_duplicate).to be true }.not_to change(Comment, :count)
      expect(resubmission).not_to be_persisted
      expect(resubmission.duplicate_of).to eq(original)
    end

    it "ignores surrounding whitespace when comparing" do
      original = build_comment
      original.save_unless_duplicate

      resubmission = event.comments.build(user:, content: "  Glad you were able to join us in Seattle!\n")
      resubmission.save_unless_duplicate

      expect(resubmission.duplicate_of).to eq(original)
    end

    it "saves the same comment again once the window has passed" do
      build_comment.save_unless_duplicate

      travel(Comment::DUPLICATE_WINDOW + 1.second) do
        expect { build_comment.save_unless_duplicate }.to change(Comment, :count).by(1)
      end
    end

    it "saves the same comment from someone else" do
      build_comment.save_unless_duplicate

      expect { event.comments.build(user: create(:user), content: "Glad you were able to join us in Seattle!").save_unless_duplicate }
        .to change(Comment, :count).by(1)
    end

    it "saves the same comment on another record" do
      build_comment.save_unless_duplicate

      expect { create(:event).comments.build(user:, content: "Glad you were able to join us in Seattle!").save_unless_duplicate }
        .to change(Comment, :count).by(1)
    end

    it "saves different content" do
      build_comment.save_unless_duplicate

      expect { event.comments.build(user:, content: "See you in Seattle!").save_unless_duplicate }.to change(Comment, :count).by(1)
    end

    it "saves the same text with different visibility or action" do
      build_comment.save_unless_duplicate

      expect { build_comment(admin_only: true).save_unless_duplicate }.to change(Comment, :count).by(1)
      expect { build_comment(action: :changes_requested).save_unless_duplicate }.to change(Comment, :count).by(1)
    end

    it "compares attachments" do
      original = build_comment
      attach(original, "attachment1.txt")
      original.save_unless_duplicate

      same_file = build_comment
      attach(same_file, "attachment1.txt")
      expect { same_file.save_unless_duplicate }.not_to change(Comment, :count)
      expect(same_file.duplicate_of).to eq(original)

      other_file = build_comment
      attach(other_file, "receipt.csv")
      expect { other_file.save_unless_duplicate }.to change(Comment, :count).by(1)

      expect { build_comment.save_unless_duplicate }.to change(Comment, :count).by(1)
    end

    it "returns false for an invalid comment" do
      comment = event.comments.build(user:, content: "")

      expect(comment.save_unless_duplicate).to be false
      expect(comment.errors[:content]).to be_present
    end

    it "locks the commentable's row before checking" do
      queries = []
      callback = ->(*, payload) { queries << payload[:sql] }

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        build_comment.save_unless_duplicate
      end

      expect(queries).to include(a_string_matching(/FROM "events".*FOR UPDATE/m))
    end

    it "doesn't lock the account of a user being commented on" do
      commented_user = create(:user)

      commented_user.comments.build(user:, content: "Hi").save_unless_duplicate

      expect(commented_user.reload).not_to be_locked
    end
  end

  describe "#reactions_by_emoji" do
    it "groups preloaded reactions the same way as the query" do
      users = create_list(:user, 3)
      Comment::Reaction.create!(comment:, reactor: users[0], emoji: "👍", created_at: 3.minutes.ago)
      Comment::Reaction.create!(comment:, reactor: users[1], emoji: "🎉", created_at: 2.minutes.ago)
      Comment::Reaction.create!(comment:, reactor: users[2], emoji: "👍", created_at: 5.minutes.ago)
      Comment::Reaction.create!(comment:, reactor: users[1], emoji: "👍", created_at: 1.minute.ago).destroy!

      queried = Comment.find(comment.id).reactions_by_emoji
      preloaded = Comment.includes(reactions: :reactor).find(comment.id).reactions_by_emoji

      expect(preloaded.transform_values { |reactions| reactions.map(&:id) }).to eq(queried.transform_values { |reactions| reactions.map(&:id) })
      expect(preloaded.keys).to eq(["👍", "🎉"])
      expect(preloaded["👍"].map(&:reactor)).to eq([users[2], users[0]])
    end
  end
end
