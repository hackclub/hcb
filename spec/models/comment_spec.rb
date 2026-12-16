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

  describe "commentable" do
    it "moves a new comment on an HcbCode onto the code's ledger item" do
      hcb_code = create(:hcb_code, ledger_item: create(:ledger_item))

      comment = create(:comment, commentable: hcb_code)

      expect(comment.reload.commentable).to eq(hcb_code.ledger_item)
      expect(hcb_code.ledger_item.comments).to contain_exactly(comment)
    end

    it "leaves a new comment on an HcbCode that has no ledger item" do
      hcb_code = create(:hcb_code)

      comment = create(:comment, commentable: hcb_code)

      expect(comment.reload.commentable).to eq(hcb_code)
    end

    it "doesn't move an existing comment when it's edited" do
      hcb_code = create(:hcb_code)
      comment = create(:comment, commentable: hcb_code)
      hcb_code.update!(ledger_item: create(:ledger_item))

      comment.update!(content: "Edited")

      expect(comment.reload.commentable).to eq(hcb_code)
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
end
