# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Documents", type: :request do
  include ActionView::RecordIdentifier

  describe "GET /documents/:id for a shared document in the admin popover" do
    let_it_be(:admin) { create(:user, :make_admin) }
    let(:document) do
      Document.create!(name: "Fiscal sponsorship agreement", user: admin,
                       file: Rack::Test::UploadedFile.new(Rails.root.join("spec/fixtures/files/receipt.png"), "image/png"))
    end
    let(:page) { Nokogiri::HTML(response.body) }

    before do
      session = create(:user_session, user: admin, verified: true, expiration_at: 1.hour.from_now)
      allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(session)
    end

    context "with the sidebar flag" do
      before { Flipper.enable(Admin::SidebarLayout::FLAG, admin) }

      it "renders just the frame, without the admin shell, inside a Turbo Frame" do
        get document_path(document, frame: true), headers: { "Turbo-Frame" => dom_id(document) }

        expect(response).to have_http_status(:ok)
        expect(response.body).not_to include("<html")
        expect(page.at_css("main.admin-app")).to be_nil
        expect(page.at_css("turbo-frame##{dom_id(document)}")).to be_present
        expect(page.at_css("a[href='#{edit_document_path(document)}']")).to be_present
        expect(response.body).to include("Download history")
      end

      it "renders the full page in the admin shell outside a Turbo Frame" do
        get document_path(document, frame: true)

        expect(response).to have_http_status(:ok)
        expect(page.at_css("main.admin-app")).to be_present
        expect(page.at_css("turbo-frame##{dom_id(document)}")).to be_nil
      end
    end

    it "ignores the frame without the sidebar flag" do
      get document_path(document, frame: true), headers: { "Turbo-Frame" => dom_id(document) }

      expect(response).to have_http_status(:ok)
      expect(page.at_css("turbo-frame##{dom_id(document)}")).to be_nil
      expect(page.at_css("main.admin-app")).to be_nil
    end
  end

  describe "letter previews" do
    let_it_be(:admin) { create(:user, :make_admin) }
    let_it_be(:event) { create(:event) }

    before do
      session = create(:user_session, user: admin, verified: true, expiration_at: 1.hour.from_now)
      allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(session)
      allow_any_instance_of(DocumentPreviewService).to receive(:run).and_return("png")
    end

    it "lets the browser cache the fiscal sponsorship letter preview privately" do
      get event_fiscal_sponsorship_letter_path(event_id: event.slug, format: "png")

      expect(response).to have_http_status(:ok)
      expect(response.headers["Cache-Control"]).to eq("max-age=3600, private")
    end

    it "lets the browser cache the verification letter preview privately" do
      allow_any_instance_of(Event).to receive(:account_number).and_return("123456789")

      get event_verification_letter_path(event_id: event.slug, format: "png")

      expect(response).to have_http_status(:ok)
      expect(response.headers["Cache-Control"]).to eq("max-age=3600, private")
    end
  end
end
