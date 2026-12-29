# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Users::ReceiptEmailsController", type: :request do
  include ActiveJob::TestHelper

  let(:user) { create(:user, email: "primary@example.com") }
  let(:user_session) { create(:user_session, user:) }

  before do
    allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(user_session)
  end

  it "adds, verifies, alerts the primary email, and removes a receipt email" do
    perform_enqueued_jobs only: MailDeliveryJob do
      post receipt_emails_path,
           params: { user_receipt_email: { email: "  Work@Example.org " } },
           headers: { "Accept" => "text/vnd.turbo-stream.html" }
    end

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("work@example.org", "Pending")

    receipt_email = user.receipt_emails.reload.sole
    verification_mail = ActionMailer::Base.deliveries.last
    expect(verification_mail.to).to contain_exactly("work@example.org")
    expect(verification_mail.body.encoded).to include(receipt_email.verification_token)

    expect {
      get verify_receipt_emails_path(token: receipt_email.verification_token)
    }.to have_enqueued_mail(User::SecurityMailer, :security_configuration_changed)
      .with(user:, change: "Receipt email work@example.org was added")

    expect(response).to redirect_to(my_inbox_path)
    expect(receipt_email.reload).to be_verified
    expect(receipt_email.verification_token).to be_nil

    expect {
      delete receipt_email_path(receipt_email), headers: { "Accept" => "text/vnd.turbo-stream.html" }
    }.to change(user.receipt_emails, :count).by(-1)
    expect(response).to have_http_status(:ok)
  end

  it "returns 422 when adding the user's primary email" do
    post receipt_emails_path,
         params: { user_receipt_email: { email: user.email } },
         headers: { "Accept" => "text/vnd.turbo-stream.html" }

    expect(response).to have_http_status(:unprocessable_content)
    expect(response.body).to include("is already your primary HCB email")
  end

  it "rejects expired, wrong-user, and already-claimed verification tokens" do
    expiring = user.receipt_emails.create!(email: "expiring@example.org")
    travel_to (User::ReceiptEmail::EXPIRATION + 1.minute).from_now do
      get verify_receipt_emails_path(token: expiring.verification_token)
    end
    expect(flash[:error]).to eq("This verification link is invalid or has expired.")
    expect(expiring.reload).to be_pending

    other = create(:user, email: "other@example.com", verified: true)
    other_email = other.receipt_emails.create!(email: "other-alt@example.org")
    get verify_receipt_emails_path(token: other_email.verification_token)
    expect(other_email.reload).to be_pending

    claimed = user.receipt_emails.create!(email: other.email)
    get verify_receipt_emails_path(token: claimed.verification_token)
    expect(flash[:error]).to include("already linked to another HCB account")
    expect(claimed.reload).to be_pending
  end

  it "enforces cooldown on resend and rotates the token after cooldown" do
    receipt_email = user.receipt_emails.create!(email: "work@example.org")
    old_token = receipt_email.verification_token

    post resend_receipt_email_path(receipt_email), headers: { "Accept" => "text/vnd.turbo-stream.html" }
    expect(response).to have_http_status(:unprocessable_content)

    travel_to (User::ReceiptEmail::RESEND_COOLDOWN + 5.seconds).from_now do
      expect {
        post resend_receipt_email_path(receipt_email), headers: { "Accept" => "text/vnd.turbo-stream.html" }
      }.to have_enqueued_mail(User::ReceiptEmailMailer, :verification)
    end
    expect(response).to have_http_status(:ok)
    expect(receipt_email.reload.verification_token).not_to eq(old_token)
  end

  it "returns 404 when resending or deleting another user's receipt email" do
    other_email = create(:user).receipt_emails.create!(email: "other-alt@example.org")

    post resend_receipt_email_path(other_email)
    expect(response).to have_http_status(:not_found)

    expect { delete receipt_email_path(other_email) }.not_to change(User::ReceiptEmail, :count)
    expect(response).to have_http_status(:not_found)
  end

  it "renders verified, pending, and expired receipt emails on /my/inbox" do
    user.receipt_emails.create!(email: "work@example.org", verified_at: Time.current)
    user.receipt_emails.create!(email: "school@example.edu")
    user.receipt_emails.create!(email: "old@example.net", verification_sent_at: 2.days.ago)

    get my_inbox_path

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Additional receipt emails (3)", "2 pending", "work@example.org", "school@example.edu", "Expired")
  end

  describe "Rack::Attack throttling" do
    around do |example|
      original_enabled = Rack::Attack.enabled
      original_store = Rack::Attack.cache.store
      Rack::Attack.enabled = true
      Rack::Attack.cache.store = ActiveSupport::Cache::MemoryStore.new
      example.run
    ensure
      Rack::Attack.enabled = original_enabled
      Rack::Attack.cache.store = original_store
    end

    it "throttles verification sends per session and per recipient email" do
      cookies["session_token"] = "test-session-token"
      5.times do |i|
        post receipt_emails_path, params: { user_receipt_email: { email: "v.ictim+tag#{i}@gmail.com" } }
        expect(response).not_to have_http_status(:too_many_requests)
        user.receipt_emails.destroy_all
      end
      post receipt_emails_path, params: { user_receipt_email: { email: "victim@gmail.com" } }
      expect(response).to have_http_status(:too_many_requests)

      cookies["session_token"] = "other-session-token"
      10.times do |i|
        post receipt_emails_path, params: { user_receipt_email: { email: "alt#{i}@example.org" } }
        expect(response).not_to have_http_status(:too_many_requests)
      end
      post receipt_emails_path, params: { user_receipt_email: { email: "alt10@example.org" } }
      expect(response).to have_http_status(:too_many_requests)
    end
  end
end
