# frozen_string_literal: true

require "rails_helper"

RSpec.describe "GET /admin/email_html", type: :request do
  let(:script) { "<img src=x onerror=alert(1)>" }

  before do
    admin_session = create(:user_session, user: create(:user, :make_admin), verified: true, expiration_at: 1.hour.from_now)

    allow_any_instance_of(SessionsHelper)
      .to receive(:find_current_session)
      .and_return(admin_session)
  end

  def get_email(content)
    message = Ahoy::Message.create!(subject: "Email", sent_at: 1.hour.ago, content: content.to_s)
    get "/admin/email_html", params: { message_id: message.id }
    expect(response).to have_http_status(:ok)
  end

  it "renders an export email's body and not its attachment" do
    ExportMailer.export_ready(
      label: "transactions",
      email: "user@example.com",
      mime_type: "text/csv",
      filename: "export.csv",
      content: "memo\n#{script}"
    ).deliver_now

    get "/admin/email_html", params: { message_id: Ahoy::Message.last.id }

    expect(response).to have_http_status(:ok)
    expect(response.media_type).to eq("text/html")
    expect(response.body).to include("transactions")
    expect(response.body).not_to include(script)
  end

  it "never renders an HTML attachment" do
    get_email(Mail.new do
      text_part { body "Plain body" }
      add_file filename: "evil.html", content: "<p>attached</p>"
    end)

    expect(response.media_type).to eq("text/plain")
    expect(response.body).to eq("Plain body")
  end

  it "renders the HTML of a text and HTML email" do
    get_email(Mail.new do
      text_part { body "Plain body" }
      html_part do
        content_type "text/html; charset=UTF-8"
        body "<p>Café</p>"
      end
    end)

    expect(response.media_type).to eq("text/html")
    expect(response.body.strip).to eq("<p>Café</p>")
  end

  it "finds the HTML when it's nested next to an attachment" do
    alternative = Mail::Part.new(content_type: "multipart/alternative")
    alternative.add_part(Mail::Part.new(content_type: "text/plain", body: "Plain body"))
    alternative.add_part(Mail::Part.new(content_type: "text/html", body: "<p>HTML body</p>"))
    mail = Mail.new(content_type: "multipart/mixed")
    mail.add_part(alternative)
    mail.add_file(filename: "export.csv", content: script)

    get_email(mail)

    expect(response.media_type).to eq("text/html")
    expect(response.body.strip).to eq("<p>HTML body</p>")
  end

  it "renders an email that is only HTML" do
    get_email(Mail.new(content_type: "text/html; charset=UTF-8", body: "<p>HTML body</p>"))

    expect(response.media_type).to eq("text/html")
    expect(response.body.strip).to eq("<p>HTML body</p>")
  end

  it "serves an email that is only text as plain text" do
    get_email(Mail.new(content_type: "text/plain; charset=UTF-8", body: script))

    expect(response.media_type).to eq("text/plain")
    expect(response.body.strip).to eq(script)
  end

  describe "sandbox" do
    let(:mail) do
      html = "<p>#{script}</p>"
      Mail.new do
        text_part { body "Plain body" }
        html_part { body html }
      end
    end
    let(:sandbox) { "sandbox allow-popups allow-popups-to-escape-sandbox" }

    it "is enforced while the site's policy is report-only" do
      get_email(mail)

      expect(response.headers["Content-Security-Policy"]).to eq(sandbox)
      expect(response.headers["X-Frame-Options"]).to eq("SAMEORIGIN")
    end

    it "is still sent when the site's policy is enforced" do
      enforced = SecureHeaders::Configuration.dup
      enforced.csp = { default_src: ["'self'"], script_src: ["'self'"] }
      enforced.csp_report_only = SecureHeaders::OPT_OUT
      allow(SecureHeaders::Configuration).to receive(:default_config).and_return(enforced.freeze)

      get "/admin/emails"
      expect(response.headers["Content-Security-Policy"]).to include("default-src 'self'")

      get_email(mail)
      expect(response.headers["Content-Security-Policy"]).to eq(sandbox)
    end
  end
end
