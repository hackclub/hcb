# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Ways to give", type: :request do
  let(:event) { create(:event, donation_page_enabled: true) }

  before { Flipper.enable(:ways_to_give_2026_12_16, event) }

  def sign_in_with(user)
    allow_any_instance_of(SessionsHelper)
      .to receive(:find_current_session)
      .and_return(create(:user_session, user:, expiration_at: 1.hour.from_now))
  end

  def stub_account_number
    allow_any_instance_of(Event).to receive_messages(account_number: "111122223333", routing_number: "121145349", bic_code: "CLNOUS66")
  end

  describe "the donation page" do
    it "lists the other ways to give without bank details" do
      stub_account_number

      get start_donation_donations_path(event)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Other ways to give")
      expect(response.body).to include("The Hack Foundation")
      expect(response.body).to include("Benevity")
      # Which bank the account is at, but not the account itself
      expect(response.body).to include("own account at Column N.A., one of HCB&#39;s banking partners")
      expect(response.body).not_to include("111122223333")
      expect(response.body).not_to include("121145349")
    end

    it "leaves them out when the ways_to_give_2026_12_16 flag is off" do
      Flipper.disable(:ways_to_give_2026_12_16)

      get start_donation_donations_path(event)

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("Other ways to give")
    end

    it "leaves them out for an organization the flag isn't enabled for" do
      other_event = create(:event, donation_page_enabled: true)

      get start_donation_donations_path(other_event)

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("Other ways to give")
    end

    it "leaves them out for a Playground Mode organization" do
      event.update!(demo_mode: true)

      get start_donation_donations_path(event)

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("Other ways to give")
    end

    %w[rejected pending unapproved].each do |state|
      it "leaves them out for a #{state} organization" do
        event.update!(aasm_state: state)

        get start_donation_donations_path(event)

        expect(response).to have_http_status(:ok)
        expect(response.body).not_to include("Other ways to give")
      end
    end

    it "says, on the page itself, to contact the organization, linking its website" do
      event.update!(website: "https://example.com/")

      get start_donation_donations_path(event)

      expect(response.body).to include('<a href="https://example.com/">example.com</a>')
      # Outside the modal, so it's read without opening anything
      page = Nokogiri::HTML5(response.body)
      page.at_css("dialog#ways_to_give").remove
      expect(page.text.squish).to include("Other ways to give Contact #{event.name} at example.com to get started.")
      expect(page.at_css("a[href='https://example.com/']")).to be_present
    end

    it "says what each way is, not only who to ask" do
      get start_donation_donations_path(event)

      panels = Nokogiri::HTML5(response.body).css("dialog#ways_to_give [role=tabpanel] > h3 + p").map { |body| body.text.squish }
      expect(panels.size).to eq(5)
      expect(panels).to all(satisfy { |body| !body.match?(/\A(Ask|Contact|Give|Send|Request|Please)\b/) })
      expect(response.body).to include("issues it through HCB with Stripe Invoicing")
      expect(response.body).to include("by email with a link to pay online by card or bank transfer")
      expect(response.body).to include("https://help.hcb.hackclub.com/en/articles/15409995-what-are-invoices-and-how-do-i-send-one")
    end

    it "doesn't show the reply-to email for donation receipts" do
      event.update!(donation_reply_to_email: "receipts@example.com", website: nil)

      get start_donation_donations_path(event)

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("receipts@example.com")
      expect(response.body).to match(/Contact .+ directly to get started\./)
      expect(response.body).to match(/Questions\? Contact .+ directly\./)
    end

    it "doesn't link a website that isn't http(s)" do
      event.update_column(:website, "javascript:alert(1)//https://example.com")

      get start_donation_donations_path(event)

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("javascript:alert(1)")
      expect(response.body).to match(/Contact .+ directly to get started\./)
      expect(response.body).to match(/Questions\? Contact .+ directly\./)
    end
  end

  describe "donor-advised funds and employer matching" do
    it "says the gift goes to The Hack Foundation, naming the organization, and asks donors to email HCB" do
      get start_donation_donations_path(event)

      expect(response.body).to include("Donor-advised funds and employer matching")
      expect(response.body).not_to include("workplace giving")
      expect(response.body).to include("Your gift goes to The Hack Foundation (EIN 81-2908499)")
      expect(response.body).to include("Through platforms such as:")
      expect(response.body).to include("Fidelity Charitable")
      expect(response.body).to include("CyberGrants")
      expect(response.body).to include("Additional comments")
      expect(response.body).to include("(##{event.id})")
      expect(response.body).to include('Email the HCB Operations team (<a href="mailto:hcb@hackclub.com">hcb@hackclub.com</a>) so they know to expect it.')
      # In the text, not in boxes of their own
      details = Nokogiri::HTML5(response.body).css("#ways_to_give_panel_daf dt").map(&:text)
      expect(details).to eq(["Recipient", "Additional comments"])
    end
  end

  describe "the details in the modal" do
    it "copies each one from a button a keyboard can reach" do
      get start_donation_donations_path(event)

      copy = Nokogiri::HTML5(response.body).at_css("button[data-controller='clipboard'][data-clipboard-text-value='The Hack Foundation']")
      expect(copy).to be_present
      expect(copy["data-action"]).to eq("clipboard#copy")
      expect(copy.at_css("[data-clipboard-target='label']").text).to eq("Copy")
      expect(copy["data-clipboard-confirm-text-value"]).to eq("Copied!")
    end

    it "links the HCB email rather than copying it" do
      get start_donation_donations_path(event)

      expect(response.body).not_to include('data-clipboard-text-value="hcb@hackclub.com"')
      expect(response.body).not_to include('data-clipboard-text-value="81-2908499"')
    end
  end

  describe "opening the modal from a link" do
    def dialog
      Nokogiri::HTML5(response.body).at_css("dialog#ways_to_give")
    end

    it "is opened by its own controller, so it stays in the page Back restores" do
      get start_donation_donations_path(event, ways_to_give: true)

      expect(dialog["data-ways-to-give-open-value"]).to eq("true")
      expect(dialog["data-controller"]).to eq("tabs ways-to-give")
      expect(dialog["data-turbo-temporary"]).to be_nil
    end

    it "stays closed without the param" do
      get start_donation_donations_path(event)

      expect(dialog["data-ways-to-give-open-value"]).to eq("false")
    end
  end

  describe "GET /:event_id/ways_to_give.pdf" do
    let(:pdf_html) { [] }

    before do
      stub_account_number
      allow(CloudflareBrowserRun).to receive(:pdf) { |html, **| pdf_html << html and "%PDF-1.4" }
    end

    it "includes bank details for managers" do
      manager = create(:user)
      create(:organizer_position, event:, user: manager, role: :manager)
      sign_in_with(manager)

      get event_ways_to_give_path(event, format: :pdf)

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("application/pdf")
      expect(response.headers["Cache-Control"]).to include("no-store")
      expect(pdf_html.last).to include("111122223333")
      expect(pdf_html.last).to include("121145349")
      # The account holder is as the account number page gives it; checks are made out to The Hack Foundation alone.
      expect(pdf_html.last).to include("#{ERB::Util.html_escape(event.name)} C/O Hack Club")
      expect(Nokogiri::HTML5(pdf_html.last).css(".field").map { |field| field.text.squish }).to include("Pay to the order of The Hack Foundation")
      # All three bank codes are in the same monospace, letters or not.
      expect(Nokogiri::HTML5(pdf_html.last).css(".field strong.mono").map(&:text)).to eq(%w[121145349 111122223333 CLNOUS66])
      expect(response.headers["Content-Disposition"]).to include('filename="CONFIDENTIAL Ways to Give to ')
    end

    it "leaves out bank details for readers" do
      reader = create(:user)
      create(:organizer_position, event:, user: reader, role: :reader)
      sign_in_with(reader)

      get event_ways_to_give_path(event, format: :pdf)

      expect(response).to have_http_status(:ok)
      expect(pdf_html.last).to include("Ways to give to")
      expect(pdf_html.last).to include("Powered by HCB")
      expect(pdf_html.last).to include("Donor-advised funds and employer matching")
      expect(pdf_html.last).to include('<a href="mailto:hcb@hackclub.com">hcb@hackclub.com</a>')
      expect(pdf_html.last).not_to include("111122223333")
      expect(response.headers["Content-Disposition"]).to include('filename="Ways to Give to ')
    end

    it "leaves out bank details for members" do
      member = create(:user)
      create(:organizer_position, event:, user: member, role: :member)
      sign_in_with(member)

      get event_ways_to_give_path(event, format: :pdf)

      expect(response).to have_http_status(:ok)
      expect(pdf_html.last).not_to include("111122223333")
      expect(pdf_html.last).not_to include("121145349")
      expect(response.headers["Content-Disposition"]).to include('filename="Ways to Give to ')
    end

    it "leaves out bank details when the routing number is missing" do
      allow_any_instance_of(Event).to receive(:routing_number).and_return(nil)
      manager = create(:user)
      create(:organizer_position, event:, user: manager, role: :manager)
      sign_in_with(manager)

      get event_ways_to_give_path(event, format: :pdf)

      expect(response).to have_http_status(:ok)
      expect(pdf_html.last).to include("can share the account and routing numbers with you.")
      expect(pdf_html.last).not_to include("111122223333")
      expect(pdf_html.last).not_to include("Contains bank details")
      expect(response.headers["Content-Disposition"]).to include('filename="Ways to Give to ')
    end

    %i[make_auditor make_admin].each do |staff|
      it "includes bank details for staff (#{staff.to_s.delete_prefix("make_")})" do
        sign_in_with(create(:user, staff))

        get event_ways_to_give_path(event, format: :pdf)

        expect(response).to have_http_status(:ok)
        expect(pdf_html.last).to include("111122223333")
        expect(pdf_html.last).to include("121145349")
        expect(response.headers["Content-Disposition"]).to include('filename="CONFIDENTIAL Ways to Give to ')
      end
    end

    it "says the organization is fiscally sponsored" do
      reader = create(:user)
      create(:organizer_position, event:, user: reader, role: :reader)
      sign_in_with(reader)

      get event_ways_to_give_path(event, format: :pdf)

      expect(pdf_html.last).to include("is fiscally sponsored by The Hack Foundation")
    end

    it "doesn't say a Hack Club affiliated project is fiscally sponsored" do
      affiliate = create(:event, donation_page_enabled: true, plan_type: Event::Plan::HackClubAffiliate)
      Flipper.enable(:ways_to_give_2026_12_16, affiliate)
      reader = create(:user)
      create(:organizer_position, event: affiliate, user: reader, role: :reader)
      sign_in_with(reader)

      get event_ways_to_give_path(affiliate, format: :pdf)

      expect(response).to have_http_status(:ok)
      expect(pdf_html.last).to include("Hack Club is a 501(c)\u2060(3) nonprofit. Our registered EIN is 81-2908499.")
      expect(pdf_html.last).not_to include("fiscally sponsored")
    end

    describe "the organization's logo" do
      def logo_src = Nokogiri::HTML5(pdf_html.last).at_css("img.org-logo")&.[]("src")

      before do
        event.logo.attach(io: file_fixture("receipt.png").open, filename: "logo.png", content_type: "image/png")
        reader = create(:user)
        create(:organizer_position, event:, user: reader, role: :reader)
        sign_in_with(reader)
      end

      it "is inlined as a small PNG rather than the original upload" do
        get event_ways_to_give_path(event, format: :pdf)

        expect(response).to have_http_status(:ok)
        expect(logo_src).to start_with("data:image/png;base64,")
        logo = MiniMagick::Image.read(Base64.strict_decode64(logo_src.delete_prefix("data:image/png;base64,")))
        expect(logo.dimensions).to eq([224, 224])
      end

      it "is left out, without failing the PDF, when it can't be resized" do
        allow_any_instance_of(ActiveStorage::Blob).to receive(:variant).and_raise(MiniMagick::Error)
        expect(Rails.error).to receive(:report).with(an_instance_of(MiniMagick::Error), hash_including(handled: true))

        get event_ways_to_give_path(event, format: :pdf)

        expect(response).to have_http_status(:ok)
        expect(logo_src).to be_nil
        expect(pdf_html.last).to include("Ways to give to")
      end
    end

    it "is not available when the ways_to_give_2026_12_16 flag is off" do
      Flipper.disable(:ways_to_give_2026_12_16)
      manager = create(:user)
      create(:organizer_position, event:, user: manager, role: :manager)
      sign_in_with(manager)

      get event_ways_to_give_path(event, format: :pdf)

      expect(response).to have_http_status(:found)
      expect(pdf_html).to be_empty
    end

    it "is not available for a demo mode organization" do
      event.update!(demo_mode: true)
      manager = create(:user)
      create(:organizer_position, event:, user: manager, role: :manager)
      sign_in_with(manager)

      get event_ways_to_give_path(event, format: :pdf)

      expect(response).to have_http_status(:found)
      expect(pdf_html).to be_empty
    end

    it "is not available for a financially frozen organization" do
      event.update!(financially_frozen: true)
      manager = create(:user)
      create(:organizer_position, event:, user: manager, role: :manager)
      sign_in_with(manager)

      get event_ways_to_give_path(event, format: :pdf)

      expect(response).to have_http_status(:found)
      expect(pdf_html).to be_empty
    end

    %w[rejected pending unapproved].each do |state|
      it "is not available for a #{state} organization" do
        event.update!(aasm_state: state)
        manager = create(:user)
        create(:organizer_position, event:, user: manager, role: :manager)
        sign_in_with(manager)

        get event_ways_to_give_path(event, format: :pdf)

        expect(response).to have_http_status(:found)
        expect(pdf_html).to be_empty
      end

      it "is not available to staff for a #{state} organization" do
        event.update!(aasm_state: state)
        sign_in_with(create(:user, :make_admin))

        get event_ways_to_give_path(event, format: :pdf)

        expect(response).to have_http_status(:found)
        expect(pdf_html).to be_empty
      end
    end

    describe "who can get it" do
      role_matrix(interface: :web,
                  allowed: %i[reader member manager parent_reader parent_member parent_manager auditor admin],
                  org: -> { authz_org.tap { Flipper.enable(:ways_to_give_2026_12_16, it) } },
                  authorizes: ->(event) { [:ways_to_give?, event] }) do |_user, event|
        get event_ways_to_give_path(event, format: :pdf)
      end
    end
  end

  describe "GET /:event_id/ways_to_give.png" do
    let(:pdf_html) { [] }

    before do
      stub_account_number
      allow(CloudflareBrowserRun).to receive(:pdf) { |html, **| pdf_html << html and "%PDF-1.4" }
      # Skip the PDF-to-PNG conversion, which needs pdftoppm and a real PDF.
      allow(IO).to receive(:popen).and_call_original
      allow(IO).to receive(:popen).with(array_including("pdftoppm"), any_args).and_return(StringIO.new("PNG"))
    end

    it "never includes bank details, even for managers" do
      manager = create(:user)
      create(:organizer_position, event:, user: manager, role: :manager)
      sign_in_with(manager)

      get event_ways_to_give_path(event, format: :png)

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("image/png")
      expect(response.headers["Cache-Control"]).to include("no-store")
      expect(pdf_html.last).to include("Ways to give to")
      expect(pdf_html.last).not_to include("111122223333")
      expect(pdf_html.last).not_to include("121145349")
    end

    it "is not available to people outside the organization" do
      sign_in_with(create(:user))

      get event_ways_to_give_path(event, format: :png)

      expect(response).to have_http_status(:found)
      expect(pdf_html).to be_empty
    end

    %w[rejected pending unapproved].each do |state|
      it "is not available for a #{state} organization" do
        event.update!(aasm_state: state)
        manager = create(:user)
        create(:organizer_position, event:, user: manager, role: :manager)
        sign_in_with(manager)

        get event_ways_to_give_path(event, format: :png)

        expect(response).to have_http_status(:found)
        expect(pdf_html).to be_empty
      end
    end
  end

  describe "the Documents tab" do
    it "lists the Ways to Give PDF" do
      reader = create(:user)
      create(:organizer_position, event:, user: reader, role: :reader)
      sign_in_with(reader)

      get event_documents_path(event)

      expect(response.body).to include("Ways to Give")
      expect(response.body).to include(event_ways_to_give_path(event_id: event.slug, format: "pdf"))
    end

    def ways_to_give_card = Nokogiri::HTML5(response.body).at_css("a#ways-to-give")

    it "warns a manager, whose PDF has the bank details in it, before it opens" do
      stub_account_number
      manager = create(:user)
      create(:organizer_position, event:, user: manager, role: :manager)
      sign_in_with(manager)

      get event_documents_path(event)

      expect(ways_to_give_card["data-controller"]).to eq("confirm")
      expect(ways_to_give_card["data-action"]).to eq("confirm#follow")
      expect(ways_to_give_card["data-confirm-title-value"]).to eq("This PDF includes bank details")
      expect(ways_to_give_card["data-confirm-message-value"]).to include("account and routing numbers, so only send it to people you trust.")
      expect(ways_to_give_card["data-confirm-message-value"]).not_to include("deposit-only")
    end

    it "also warns about an account number that can send money" do
      stub_account_number
      allow_any_instance_of(Event).to receive(:column_account_number).and_return(instance_double(Column::AccountNumber, deposit_only?: false))
      manager = create(:user)
      create(:organizer_position, event:, user: manager, role: :manager)
      sign_in_with(manager)

      get event_documents_path(event)

      expect(ways_to_give_card["data-confirm-message-value"]).to include("isn't deposit-only, so anyone with it could try to debit your account. Contact HCB Operations at hcb@hackclub.com")
    end

    it "doesn't warn a reader, whose PDF leaves the bank details out" do
      stub_account_number
      reader = create(:user)
      create(:organizer_position, event:, user: reader, role: :reader)
      sign_in_with(reader)

      get event_documents_path(event)

      expect(ways_to_give_card["href"]).to eq(event_ways_to_give_path(event_id: event.slug, format: "pdf"))
      expect(ways_to_give_card["data-controller"]).to be_nil
    end

    it "leaves it out for a financially frozen organization" do
      event.update!(financially_frozen: true)
      reader = create(:user)
      create(:organizer_position, event:, user: reader, role: :reader)
      sign_in_with(reader)

      get event_documents_path(event)

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include(event_ways_to_give_path(event_id: event.slug, format: "pdf"))
    end

    %w[rejected pending unapproved].each do |state|
      it "leaves it out for a #{state} organization" do
        event.update!(aasm_state: state)
        reader = create(:user)
        create(:organizer_position, event:, user: reader, role: :reader)
        sign_in_with(reader)

        get event_documents_path(event)

        expect(response).to have_http_status(:ok)
        expect(response.body).not_to include(event_ways_to_give_path(event_id: event.slug, format: "pdf"))
      end
    end

    it "leaves it out when the ways_to_give_2026_12_16 flag is off" do
      Flipper.disable(:ways_to_give_2026_12_16)
      reader = create(:user)
      create(:organizer_position, event:, user: reader, role: :reader)
      sign_in_with(reader)

      get event_documents_path(event)

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include(event_ways_to_give_path(event_id: event.slug, format: "pdf"))
    end
  end

  describe "the PDF tab in the Share modal" do
    let(:manager) { create(:user) }

    before do
      stub_account_number
      create(:organizer_position, event:, user: manager, role: :manager)
      sign_in_with(manager)
    end

    def account_number(deposit_only:)
      instance_double(Column::AccountNumber, deposit_only?: deposit_only)
    end

    it "warns before sharing an account number that can also send money" do
      allow_any_instance_of(Event).to receive(:column_account_number).and_return(account_number(deposit_only: false))

      get event_donation_overview_path(event)

      expect(response.body).to include("This account number can also send money")
      # Only admins can change it, so managers are pointed to HCB rather than the account number page.
      expect(response.body).to match(/Contact HCB Operations at\s+<a[^>]*href="mailto:hcb@hackclub\.com"/)
      expect(response.body).not_to include("You can make it deposit-only")
    end

    it "doesn't warn for a deposit-only account number" do
      allow_any_instance_of(Event).to receive(:column_account_number).and_return(account_number(deposit_only: true))

      get event_donation_overview_path(event)

      expect(response.body).to include("Download PDF")
      expect(response.body).not_to include("This account number can also send money")
    end

    it "downloads the PDF, and says to share one with bank details only with people you trust" do
      allow_any_instance_of(Event).to receive(:column_account_number).and_return(account_number(deposit_only: true))

      get event_donation_overview_path(event)

      link = Nokogiri::HTML5(response.body).at_css("a[href='#{event_ways_to_give_path(event, format: :pdf)}'][download]")
      expect(link).to be_present
      expect(link["target"]).to be_nil
      expect(response.body).to include("send it to people you trust")
      expect(response.body).not_to include("every way to give")
    end

    it "has no PDF tab when the ways_to_give_2026_12_16 flag is off" do
      Flipper.disable(:ways_to_give_2026_12_16)

      get event_donation_overview_path(event)

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("Download PDF")
    end
  end
end
