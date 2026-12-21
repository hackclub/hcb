# frozen_string_literal: true

require "rails_helper"

RSpec.describe Api::V4::CommentsController do
  # Comments are the one resource with limited admin scopes: `admin:comments:read` /
  # `admin:comments:write` grant admin access to comments (and nothing else in the API).
  describe "#index" do
    render_views

    let(:hcb_code) { create(:hcb_code) }
    let!(:comment)       { create(:comment, commentable: hcb_code) }
    let!(:admin_comment) { create(:comment, commentable: hcb_code, admin_only: true) }

    def get_index(viewer:, scopes:)
      token = create(:api_token, user: viewer, scopes:)
      request.headers["Authorization"] = "Bearer #{token.plaintext_token}"
      get(:index, params: { transaction_id: hcb_code.public_id }, as: :json)
    end

    it "returns every comment for an admin whose token carries admin:comments:read" do
      get_index(viewer: create(:user, access_level: :admin), scopes: "admin:comments:read")

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.map { |c| c["id"] }).to contain_exactly(comment.public_id, admin_comment.public_id)
    end

    it "returns 403 when the admin's token carries no admin scope" do
      get_index(viewer: create(:user, access_level: :admin), scopes: "")

      expect(response).to have_http_status(:forbidden)
    end

    it "returns 403 when the token only carries admin:comments:write" do
      get_index(viewer: create(:user, access_level: :admin), scopes: "admin:comments:write")

      expect(response).to have_http_status(:forbidden)
    end

    it "returns 403 for a non-admin user even when the token carries admin:comments:read" do
      get_index(viewer: create(:user), scopes: "admin:comments:read")

      expect(response).to have_http_status(:forbidden)
    end

    it "still works with the blanket admin:read scope" do
      get_index(viewer: create(:user, access_level: :admin), scopes: "admin:read")

      expect(response).to have_http_status(:ok)
    end

    it "lists the ledger item's comments when the transaction has one" do
      hcb_code.update!(ledger_item: create(:ledger_item))
      item_comment = create(:comment, commentable: hcb_code.ledger_item)

      get_index(viewer: create(:user, access_level: :admin), scopes: "admin:comments:read")

      expect(response.parsed_body.map { |c| c["id"] }).to contain_exactly(item_comment.public_id)
    end

    it "hides admin-only comments from a member of the organization" do
      event = create(:event)
      member = create(:user)
      create(:organizer_position, user: member, event:)
      member_hcb_code = create(:canonical_pending_transaction, event:).local_hcb_code
      visible = create(:comment, commentable: member_hcb_code.ledger_item)
      create(:comment, commentable: member_hcb_code.ledger_item, admin_only: true)

      request.headers["Authorization"] = "Bearer #{create(:api_token, user: member).token}"
      get(:index, params: { transaction_id: member_hcb_code.public_id }, as: :json)

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.map { |c| c["id"] }).to contain_exactly(visible.public_id)
    end
  end

  describe "#create" do
    let(:hcb_code) { create(:hcb_code) }

    def post_admin_comment(viewer:, scopes:)
      token = create(:api_token, user: viewer, scopes:)
      request.headers["Authorization"] = "Bearer #{token.plaintext_token}"
      post(:create, params: { transaction_id: hcb_code.public_id, content: "hi", admin_only: true }, as: :json)
    end

    it "creates an admin-only comment when the token carries admin:comments:read and admin:comments:write" do
      post_admin_comment(viewer: create(:user, access_level: :admin), scopes: "admin:comments:read admin:comments:write")

      expect(response).to have_http_status(:created)
      expect(hcb_code.comments.last).to be_admin_only
    end

    it "returns 403 when the token only carries admin:comments:read" do
      post_admin_comment(viewer: create(:user, access_level: :admin), scopes: "admin:comments:read")

      expect(response).to have_http_status(:forbidden)
      expect(hcb_code.comments).to be_empty
    end

    it "still works with the blanket admin:read and admin:write scopes" do
      post_admin_comment(viewer: create(:user, access_level: :admin), scopes: "admin:read admin:write")

      expect(response).to have_http_status(:created)
    end

    it "puts the comment on the transaction's ledger item when it has one" do
      hcb_code.update!(ledger_item: create(:ledger_item))

      post_admin_comment(viewer: create(:user, access_level: :admin), scopes: "admin:read admin:write")

      expect(response).to have_http_status(:created)
      expect(hcb_code.ledger_item.comments.sole).to be_admin_only
      expect(hcb_code.comments).to be_empty
    end

    it "returns the earlier comment for a retried Idempotency-Key" do
      token = create(:api_token, user: create(:user, access_level: :admin), scopes: "admin:read admin:write")
      request.headers["Authorization"] = "Bearer #{token.plaintext_token}"
      request.headers["Idempotency-Key"] = SecureRandom.uuid

      post(:create, params: { transaction_id: hcb_code.public_id, content: "hi" }, as: :json)
      expect(response).to have_http_status(:created)
      original = hcb_code.comments.sole

      post(:create, params: { transaction_id: hcb_code.public_id, content: "hi" }, as: :json)
      expect(response).to have_http_status(:ok)
      expect(hcb_code.comments.reload.sole).to eq(original)
    end
  end

  describe "#destroy" do
    let(:event) { create(:event) }
    let(:hcb_code) { create(:canonical_pending_transaction, event:).local_hcb_code }
    let(:author) { create(:user) }
    let!(:comment) { create(:comment, commentable: hcb_code, user: author) }

    before { create(:organizer_position, user: author, event:) }

    def delete_comment(viewer:, scopes: "")
      token = create(:api_token, user: viewer, scopes:)
      request.headers["Authorization"] = "Bearer #{token.plaintext_token}"
      delete(:destroy, params: { id: comment.public_id }, as: :json)
    end

    it "lets the author delete their own comment" do
      delete_comment(viewer: author)

      expect(response).to have_http_status(:ok)
      expect(comment.reload).to be_deleted
    end

    it "returns 403 for another member of the organization" do
      other_member = create(:user)
      create(:organizer_position, user: other_member, event:)

      delete_comment(viewer: other_member)

      expect(response).to have_http_status(:forbidden)
      expect(comment.reload).not_to be_deleted
    end

    it "lets an admin delete someone else's comment when the token carries admin:comments:write" do
      delete_comment(viewer: create(:user, access_level: :admin), scopes: "admin:comments:write")

      expect(response).to have_http_status(:ok)
      expect(comment.reload).to be_deleted
    end

    it "returns 403 for an admin whose token carries only admin:comments:read" do
      delete_comment(viewer: create(:user, access_level: :admin), scopes: "admin:comments:read")

      expect(response).to have_http_status(:forbidden)
      expect(comment.reload).not_to be_deleted
    end
  end

  describe "#update", versioning: true do
    render_views

    let(:event) { create(:event) }
    let(:hcb_code) { create(:disbursement, source_event: event).outgoing_disbursement.local_hcb_code }
    let(:comment) { create(:comment, commentable: hcb_code, user:, content: "Original content", admin_only: false) }

    def authenticate_as(user, scopes: nil)
      token = create(:api_token, user:, scopes:)
      request.headers["Authorization"] = "Bearer #{token.plaintext_token}"
    end

    def update_comment(params)
      patch :update, params: { id: comment.public_id, **params }, as: :json
    end

    context "as an admin with admin:comments:read and admin:comments:write" do
      let(:user) { create(:user, access_level: :admin) }

      before { authenticate_as(user, scopes: "admin:comments:read admin:comments:write") }

      it "updates the content" do
        update_comment(content: "Edited content")

        expect(response).to have_http_status(:ok)
        expect(comment.reload.content).to eq("Edited content")
        expect(response.parsed_body).to include("content" => "Edited content")
      end

      context "when admin_only is omitted" do
        it "leaves a public comment public" do
          expect { update_comment(content: "Edited content") }.not_to(change { comment.reload.admin_only }.from(false))

          expect(response).to have_http_status(:ok)
          expect(response.parsed_body).not_to have_key("admin_only")
        end

        it "leaves an admin-only comment admin-only" do
          comment.update!(admin_only: true)

          expect { update_comment(content: "Edited content") }.not_to(change { comment.reload.admin_only }.from(true))

          expect(response).to have_http_status(:ok)
          expect(comment.reload.content).to eq("Edited content")
          expect(response.parsed_body).to include("admin_only" => true)
        end
      end

      context "when admin_only is a boolean" do
        it "marks a public comment as admin-only, leaving the content alone" do
          expect { update_comment(admin_only: true) }.to change { comment.reload.admin_only }.from(false).to(true)

          expect(response).to have_http_status(:ok)
          expect(comment.reload.content).to eq("Original content")
          expect(response.parsed_body).to include("admin_only" => true, "content" => "Original content")
        end

        it "marks an admin-only comment as public" do
          comment.update!(admin_only: true)

          expect { update_comment(admin_only: false) }.to change { comment.reload.admin_only }.from(true).to(false)

          expect(response).to have_http_status(:ok)
          expect(response.parsed_body).not_to have_key("admin_only")
        end
      end

      context "when admin_only is not a boolean" do
        {
          "true"   => true,
          "false"  => false,
          "t"      => true,
          "f"      => false,
          "0"      => false,
          "1"      => true,
          0        => false,
          1        => true,
          2        => true,
          "yes"    => true,
          "banana" => true,
        }.each do |value, expected|
          it "casts #{value.inspect} to #{expected}" do
            update_comment(admin_only: value)

            expect(response).to have_http_status(:ok)
            expect(comment.reload.admin_only).to eq(expected)
          end
        end

        it "rejects a value that casts to nil" do
          comment.update!(admin_only: true)

          expect { update_comment(admin_only: "") }.not_to(change { comment.reload.admin_only }.from(true))

          expect(response).to have_http_status(:internal_server_error)
          expect(response.parsed_body).to eq(
            {
              "error"    => "internal_error",
              "messages" => ["Internal database error"]
            }
          )
        end
      end
    end

    context "as an organizer who is not an auditor" do
      let(:user) { create(:user) }

      before do
        create(:organizer_position, user:, event:)
        authenticate_as(user)
      end

      it "edits the content of its own public comment" do
        update_comment(content: "Edited content")

        expect(response).to have_http_status(:ok)
        expect(comment.reload.content).to eq("Edited content")
      end

      it "leaves admin_only alone when it is omitted" do
        expect { update_comment(content: "Edited content") }.not_to(change { comment.reload.admin_only }.from(false))

        expect(response).to have_http_status(:ok)
      end

      it "cannot make its own comment admin-only" do
        expect { update_comment(admin_only: true) }.not_to(change { comment.reload.admin_only }.from(false))

        expect(response).to have_http_status(:forbidden)
        expect(response.parsed_body).to eq({ "error" => "not_authorized" })
      end

      ["true", "t", "1", 1, 2, "yes", "banana"].each do |value|
        it "cannot make its own comment admin-only with #{value.inspect}" do
          expect { update_comment(admin_only: value) }.not_to(change { comment.reload.admin_only }.from(false))

          expect(response).to have_http_status(:forbidden)
        end
      end

      it "cannot edit a comment that is already admin-only" do
        comment.update!(admin_only: true)

        expect { update_comment(content: "Edited content") }.not_to(change { comment.reload.attributes })

        expect(response).to have_http_status(:forbidden)
      end

      it "cannot make an admin-only comment public" do
        comment.update!(admin_only: true)

        expect { update_comment(admin_only: false) }.not_to(change { comment.reload.admin_only }.from(true))

        expect(response).to have_http_status(:forbidden)
      end

      it "ignores a non-scalar admin_only value" do
        expect { update_comment(admin_only: { hacked: true }) }.not_to(change { comment.reload.admin_only }.from(false))

        expect(response).to have_http_status(:ok)
      end

      it "may still set admin_only to a falsy value" do
        expect { update_comment(admin_only: "false") }.not_to(change { comment.reload.admin_only }.from(false))

        expect(response).to have_http_status(:ok)
      end
    end

    context "as an auditor whose token only carries admin:read" do
      let(:user) { create(:user, :make_auditor) }

      before { authenticate_as(user, scopes: "admin:read") }

      it "edits the content of its own comment" do
        update_comment(content: "Edited content")

        expect(response).to have_http_status(:ok)
        expect(comment.reload.content).to eq("Edited content")
      end

      it "cannot change admin_only without admin:write" do
        expect { update_comment(admin_only: true) }.not_to(change { comment.reload.admin_only }.from(false))

        expect(response).to have_http_status(:forbidden)
      end
    end

    context "when a file is passed" do
      let(:user) { create(:user) }

      before do
        create(:organizer_position, user:, event:)
        authenticate_as(user)
      end

      it "ignores the file" do
        patch :update, params: {
          id: comment.public_id,
          content: "Edited content",
          file: fixture_file_upload("attachment1.txt", "text/plain")
        }, format: :json

        expect(response).to have_http_status(:ok)
        expect(comment.reload.content).to eq("Edited content")
        expect(comment.file).not_to be_attached
      end
    end

    context "when the comment belongs to someone else" do
      let(:user) { create(:user) }

      before do
        create(:organizer_position, user:, event:)

        other_user = create(:user)
        create(:organizer_position, user: other_user, event:)
        authenticate_as(other_user)
      end

      it "is forbidden" do
        expect { update_comment(content: "Edited content", admin_only: true) }.not_to(change { comment.reload.attributes })

        expect(response).to have_http_status(:forbidden)
        expect(response.parsed_body).to eq({ "error" => "not_authorized" })
      end
    end
  end
end
