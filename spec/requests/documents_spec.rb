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

  describe "POST /documents without a file" do
    let(:admin) { create(:user, :make_admin) }
    let(:page) { Nokogiri::HTML(response.body) }

    before do
      session = create(:user_session, user: admin, verified: true, expiration_at: 1.hour.from_now)
      allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(session)
    end

    it "shows an organization's form again, under its nav" do
      event = create(:event)

      post documents_path, params: { document: { event_id: event.id, name: "Bylaws" } }

      expect(response).to have_http_status(:unprocessable_content)
      expect(page.at_css("form[action='#{documents_path}']")).to be_present
      expect(response.body).to include(event.name)
    end

    it "shows a shared document's form again in the admin shell" do
      post documents_path, params: { document: { name: "Bylaws" } }

      expect(response).to have_http_status(:unprocessable_content)
      expect(page.at_css("main.admin-app")).to be_present
      expect(page.at_css("form[action='#{documents_path}']")).to be_present
    end
  end

  describe "GET /documents/:id/download" do
    let(:event) { create(:event) }
    let(:user) { create(:user) }

    def create_document(event:)
      Document.create!(name: "Fiscal sponsorship agreement", user: create(:user), event:,
                       file: Rack::Test::UploadedFile.new(Rails.root.join("spec/fixtures/files/receipt.png"), "image/png"))
    end

    before do
      session = create(:user_session, user:, verified: true, expiration_at: 1.hour.from_now)
      allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(session)
    end

    it "lets any signed-in user download a common document" do
      document = create_document(event: nil)

      expect { get document_download_path(document) }.to change { document.downloads.count }.by(1)
      expect(response.location).to include("/rails/active_storage/")
    end

    it "lets a reader of the organization download its document" do
      create(:organizer_position, event:, user:, role: :reader)
      document = create_document(event:)

      expect { get document_download_path(document) }.to change { document.downloads.count }.by(1)
      expect(response.location).to include("/rails/active_storage/")
    end

    it "refuses someone outside the organization" do
      document = create_document(event:)

      expect { get document_download_path(document) }.not_to(change { document.downloads.count })
      expect(response.location.to_s).not_to include("/rails/active_storage/")
    end

    context "when the organization has been deleted" do
      let!(:document) { create_document(event:) }

      before { event.destroy! }

      it "refuses someone outside the organization, by slug or by ID" do
        [document.slug, document.id].each do |id|
          expect { get document_download_path(id) }.not_to(change { document.downloads.count })
          expect(response.location.to_s).not_to include("/rails/active_storage/")
        end
      end

      context "as an auditor" do
        let(:user) { create(:user, :make_auditor) }

        it "still shows the document's page" do
          get document_path(document)

          expect(response).to have_http_status(:ok)
          expect(response.body).to include(document.name)
        end

        it "still allows the download" do
          expect { get document_download_path(document) }.to change { document.downloads.count }.by(1)
          expect(response.location).to include("/rails/active_storage/")
        end
      end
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

  describe "who can get the verification letter" do
    let(:user) { create(:user) }
    let(:event) { create(:event) }
    let(:page) { Nokogiri::HTML(response.body) }

    before do
      session = create(:user_session, user:, verified: true, expiration_at: 1.hour.from_now)
      allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(session)
      allow_any_instance_of(DocumentPreviewService).to receive(:run).and_return("png")
      allow(CloudflareBrowserRun).to receive(:pdf).and_return("%PDF-letter")
      allow_any_instance_of(Event).to receive(:account_number).and_return("123456789")
    end

    def letter_statuses(letter)
      %w[pdf png].map do |format|
        get "/#{event.slug}/#{letter}.#{format}"
        response.body.in?(["%PDF-letter", "png"]) ? :sent : :refused
      end
    end

    def linked_letters
      get event_documents_path(event_id: event.slug)
      expect(response).to have_http_status(:ok)

      %w[verification_letter fiscal_sponsorship_letter].select do |letter|
        page.at_css("a[href$='/#{letter}.pdf']") || page.at_css("img[src$='/#{letter}.png']")
      end
    end

    %i[reader member].each do |role|
      it "keeps it from a #{role}, who still gets the fiscal sponsorship letter" do
        create(:organizer_position, event:, user:, role:)

        expect(letter_statuses("verification_letter")).to eq([:refused, :refused])
        expect(letter_statuses("fiscal_sponsorship_letter")).to eq([:sent, :sent])
        expect(linked_letters).to eq(["fiscal_sponsorship_letter"])
      end
    end

    it "sends it to a manager" do
      create(:organizer_position, event:, user:, role: :manager)

      expect(letter_statuses("verification_letter")).to eq([:sent, :sent])
      expect(linked_letters).to eq(%w[verification_letter fiscal_sponsorship_letter])
    end

    context "as an auditor" do
      let(:user) { create(:user, :make_auditor) }

      it "sends it" do
        expect(letter_statuses("verification_letter")).to eq([:sent, :sent])
        expect(linked_letters).to eq(%w[verification_letter fiscal_sponsorship_letter])
      end
    end

    it "keeps it from a manager when the plan has no account numbers" do
      create(:organizer_position, event:, user:, role: :manager)
      event.plan.update!(type: Event::Plan::SpendOnly.name)

      expect(letter_statuses("verification_letter")).to eq([:refused, :refused])
      expect(letter_statuses("fiscal_sponsorship_letter")).to eq([:sent, :sent])
      expect(linked_letters).to eq(["fiscal_sponsorship_letter"])
    end

    it "keeps it from a manager of an organization in demo mode" do
      create(:organizer_position, event:, user:, role: :manager)
      event.update!(demo_mode: true)

      expect(letter_statuses("verification_letter")).to eq([:refused, :refused])
    end
  end
end
