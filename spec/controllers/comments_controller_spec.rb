# frozen_string_literal: true

require "rails_helper"

RSpec.describe CommentsController do
  include SessionSupport

  describe "#create" do
    let(:user) { create(:user, :make_admin) }
    let(:hcb_code) { create(:canonical_pending_transaction).local_hcb_code }

    before { create_session(user, verified: true) }

    def post_blank_comment
      post(:create, params: { hcb_code_id: hcb_code.hashid, comment: { commentable_type: "HcbCode", commentable_id: hcb_code.id, content: "" } })
    end

    it "flashes validation errors back into the frame it was submitted from" do
      request.headers["Turbo-Frame"] = hcb_code.public_id

      post_blank_comment

      expect(response).to redirect_to(hcb_code.ledger_item)
      expect(flash[:error]).to eq("Content can't be blank")
    end

    context "outside of a frame" do
      render_views

      it "re-renders the form with errors" do
        post_blank_comment

        expect(response).to have_http_status(:unprocessable_content)
        expect(response.body).to include("We couldn&#39;t save this comment because of 1 error.", "Content can&#39;t be blank")
      end

      it "only sends the errors back to Turbo, for the form of the transaction's ledger item" do
        post(:create, params: { hcb_code_id: hcb_code.hashid, comment: { commentable_type: "HcbCode", commentable_id: hcb_code.id, content: "" } }, format: :turbo_stream)

        expect(response).to have_http_status(:unprocessable_content)
        expect(response.body).to include(%(target="comment_errors_ledger_item_#{hcb_code.ledger_item.id}"))
        expect(response.body).to include("We couldn&#39;t save this comment because of 1 error.", "Content can&#39;t be blank")
      end
    end
  end

  describe "#create on a transaction with a ledger item" do
    let(:user) { create(:user, :make_admin) }
    let(:hcb_code) { create(:canonical_pending_transaction).local_hcb_code }
    let(:ledger_item) { hcb_code.ledger_item }

    before { create_session(user, verified: true) }

    it "puts a comment posted to the ledger item on the item" do
      expect do
        post(:create, params: { ledger_item_id: ledger_item.hashid, comment: { commentable_type: "Ledger::Item", commentable_id: ledger_item.id, content: "Hi!" } })
      end.to change { ledger_item.comments.count }.by(1)

      expect(response).to redirect_to(ledger_item)
    end

    it "moves a comment posted to the HCB code onto its ledger item" do
      expect do
        post(:create, params: { hcb_code_id: hcb_code.hashid, comment: { commentable_type: "HcbCode", commentable_id: hcb_code.id, content: "Hi!" } })
      end.to change { ledger_item.comments.count }.by(1)

      expect(hcb_code.comments).to be_empty
    end

    it "puts a comment shared with the other side of a transfer on the transfer" do
      disbursement = create(:disbursement)
      ledger_item = create(:ledger_item, linked_object: disbursement.outgoing_disbursement)

      expect do
        post(:create, params: { ledger_item_id: ledger_item.hashid, comment: { commentable_type: "Ledger::Item", commentable_id: ledger_item.id, comment_target: "shared", content: "Thanks!" } })
      end.to change { disbursement.comments.count }.by(1)

      expect(ledger_item.comments).to be_empty
    end

    it "shows a shared comment's errors in the form it was written in, not the transfer's" do
      disbursement = create(:disbursement)
      ledger_item = create(:ledger_item, linked_object: disbursement.outgoing_disbursement)

      post(:create, params: { ledger_item_id: ledger_item.hashid, comment: { commentable_type: "Ledger::Item", commentable_id: ledger_item.id, comment_target: "shared", content: "" } }, format: :turbo_stream)

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include(%(target="comment_errors_ledger_item_#{ledger_item.id}"))
    end
  end

  describe "#create on a contractor's invoice" do
    let(:event) { create(:event) }
    let(:legal_entity) { create(:legal_entity) }
    let(:payee) { create(:payee, event:, legal_entity:) }
    let(:position) { create(:payroll_position, payee:, aasm_state: :onboarded) }
    let(:invoice) { position.invoices.create!(name: "Hours", amount_cents: 50_00, start_date: position.start_date, end_date: position.start_date) }

    before { allow(User).to receive(:system_user).and_return(create(:user, email: User::SYSTEM_USER_EMAIL)) }

    def post_comment
      post(:create, params: { payroll_invoice_id: invoice.hashid, comment: { commentable_type: "Payroll::Invoice", commentable_id: invoice.id, content: "Looks right." } })
    end

    it "lets an organizer comment" do
      organizer = create(:user)
      create(:organizer_position, event:, user: organizer)
      create_session(organizer, verified: true)

      post_comment

      expect(response).to redirect_to(payroll_invoice_path(invoice))
      expect(invoice.comments.sole).to have_attributes(user: organizer, content: "Looks right.")
    end

    it "denies the contractor being paid, along with anyone else outside the organization" do
      contractor = create(:user)
      create(:legal_entity_user, legal_entity:, user: contractor)

      [contractor, create(:user)].each do |user|
        create_session(user, verified: true)

        post_comment

        expect(response).to redirect_to(root_path)
      end
      expect(invoice.comments).to be_empty
    end
  end

  describe "#create on a transfer between organizations" do
    let(:user) { create(:user, :make_admin) }
    let(:disbursement) { create(:disbursement) }
    let(:hcb_code) { HcbCode.find_or_create_by(hcb_code: disbursement.outgoing_hcb_code) }

    before { create_session(user, verified: true) }

    def post_comment(comment_target)
      post(:create, params: { hcb_code_id: hcb_code.hashid, comment: { commentable_type: "HcbCode", commentable_id: hcb_code.id, comment_target:, content: "Thanks!" } })
    end

    it "keeps a private comment on the transaction" do
      expect { post_comment("private") }.to change { hcb_code.comments.count }.by(1)
    end

    it "puts a shared comment on the transfer" do
      expect { post_comment("shared") }.to change { disbursement.comments.count }.by(1)
      expect(hcb_code.comments).to be_empty
    end
  end

  describe "#edit" do
    render_views

    it "renders the nav for the ledger item's event" do
      create_session(create(:user, :make_admin), verified: true)
      event = create(:event, name: "Daydream Denver")
      item = create(:ledger_item)
      create(:ledger_mapping, :on_primary, ledger: event.ledger, ledger_item: item)
      comment = create(:comment, commentable: item)

      get(:edit, params: { id: comment.id })

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Daydream Denver")
    end
  end

  describe "#create on a payment's payout" do
    let(:user) { create(:user, :make_admin) }
    let(:event) { create(:event, :with_positive_balance) }
    let(:payment) { create(:payment, :rejected, payee: create(:payee, event:, legal_entity: create(:legal_entity, :business))) }
    let(:wire) { create(:wire, account_number: "DE89370400440532013000", event:) }
    let(:hcb_code) { wire.local_hcb_code }
    let(:ledger_item) { hcb_code.reload.ledger_item }

    before do
      stub_request(:get, /api\.column\.com\/institutions/).to_return_json(status: 200, body: { country_code: "DE" })
      create(:payment_attempt, :wire, payment:, payout: wire, aasm_state: "rejected", payout_method: create(:legal_entity_payout_method_wire, details: build(:wire_payout_method_details, account_number: "DE89370400440532013000", bic_code: "DEUTDEDB", recipient_country: :DE, address_city: "Berlin", address_postal_code: "10115", address_state: "Berlin")))
      create_session(user, verified: true)
    end

    def post_comment(comment_target)
      post(:create, params: { hcb_code_id: hcb_code.hashid, comment: { commentable_type: "HcbCode", commentable_id: hcb_code.id, comment_target:, content: "Thanks!" } })
    end

    it "keeps a private comment on the transaction's ledger item" do
      expect { post_comment("private") }.to change { ledger_item.comments.count }.by(1)
      expect(hcb_code.comments).to be_empty
      expect(payment.comments).to be_empty
    end

    it "puts a shared comment on the payment" do
      expect { post_comment("shared") }.to change { payment.comments.count }.by(1)
      expect(hcb_code.all_comments).to eq(payment.comments)
    end

    it "puts a comment shared from the ledger item on the payment" do
      expect do
        post(:create, params: { ledger_item_id: ledger_item.hashid, comment: { commentable_type: "Ledger::Item", commentable_id: ledger_item.id, comment_target: "shared", content: "Thanks!" } })
      end.to change { payment.comments.count }.by(1)

      expect(ledger_item.comments).to be_empty
    end
  end

  describe "#destroy" do
    render_views

    it "streams the new comment count into the item's ledger row" do
      create_session(create(:user, :make_admin), verified: true)
      ledger_item = create(:canonical_pending_transaction).local_hcb_code.ledger_item
      comments = create_list(:comment, 2, commentable: ledger_item)
      ledger_item.reload
      expect(ledger_item.comment_count).to eq(2)

      delete(:destroy, params: { id: comments.first.id }, format: :turbo_stream)

      stream = Nokogiri::HTML5.fragment(response.body).at_css("turbo-stream[targets='.badges_ledger_item_#{ledger_item.id}']")
      expect(stream["action"]).to eq("replace")
      expect(stream.inner_html).to include('aria-label="1 comment"')
    end
  end

  context "models including Commentable" do
    it "are explicitly registered" do
      Rails.application.eager_load!

      ApplicationRecord.descendants
                       .filter { _1.include?(Commentable) }
                       .each do |klass|
        expect(CommentsController::COMMENTABLE_TYPE_MAP).to have_key(klass.to_s)
      end
    end
  end

  describe "#update", versioning: true do
    let(:event) { create(:event) }
    let(:user) { create(:user) }
    let(:hcb_code) { create(:disbursement, source_event: event).outgoing_disbursement.local_hcb_code }
    let(:comment) { create(:comment, commentable: hcb_code, user:, content: "Original content") }

    before do
      create(:organizer_position, user:, event:)
      create_session(user, verified: true)
    end

    def update_comment(params)
      patch :update, params: { id: comment.to_param, comment: params }
    end

    it "edits the content of its own comment" do
      update_comment(content: "Edited content")

      expect(response).to have_http_status(:found)
      expect(comment.reload.content).to eq("Edited content")
    end

    it "ignores the file" do
      update_comment(content: "Edited content", file: fixture_file_upload("attachment1.txt", "text/plain"))

      expect(response).to have_http_status(:found)
      expect(comment.reload.file).not_to be_attached
    end

    it "cannot make its own comment admin-only" do
      expect { update_comment(admin_only: true) }.not_to(change { comment.reload.admin_only }.from(false))
      expect(flash[:error]).to eq("You are not authorized to perform this action.")
    end

    it "cannot edit a comment that is already admin-only" do
      comment.update!(admin_only: true)

      expect { update_comment(content: "Edited content") }.not_to(change { comment.reload.content })
      expect(flash[:error]).to eq("You are not authorized to perform this action.")
    end
  end
end
