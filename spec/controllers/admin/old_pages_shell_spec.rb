# frozen_string_literal: true

require "rails_helper"

# Admin pages served outside the admin namespace (the "Old tools" in the
# admin sidebar, a user's admin settings and details), plus a few
# AdminController pages, render in the admin shell.
#
# See app/controllers/concerns/admin/shell.rb.
RSpec.shared_context "admin old pages" do
  include SessionSupport
  render_views

  let_it_be(:admin) { create(:user, :make_admin) }
  def page
    Nokogiri::HTML(response.body)
  end

  before { create_session(admin, verified: true) }

  def admin_shell?
    page.at_css("main.admin-app").present?
  end

  # Turbo frame requests get turbo-rails' bare frame layout, not a whole page
  # (every page layout renders the tooltip container).
  def frame_layout?
    page.at_css("#tooltip-container").nil?
  end

  def page_heading
    page.at_css("#main h2")&.text&.squish
  end

  # Renders the page, checking it's in the admin shell under the heading.
  def expect_in_shell(heading:)
    yield
    expect(response).to have_http_status(:ok)
    expect(admin_shell?).to be(true)
    expect(page_heading).to eq(heading)
    expect(page.css("#main h1")).to be_empty

    page
  end
end

RSpec.describe GSuiteAccountsController, type: :controller do
  include_context "admin old pages"

  it "renders the accounts in the admin shell" do
    under_review = create(:g_suite_account, accepted_at: nil)
    accepted = create(:g_suite_account)

    doc = expect_in_shell(heading: "Google Workspace accounts") { get :index }

    expect(doc.css("a[href='#{edit_g_suite_account_path(under_review)}']").size).to eq(2)
    expect(doc.at_css("a[href='#{edit_g_suite_account_path(accepted)}']")).to be_present
    expect(doc.at_css(".table-container .table-footer")).to be_present
  end
end

RSpec.describe EmburseCardsController, type: :controller do
  include_context "admin old pages"

  it "renders in the admin shell" do
    doc = expect_in_shell(heading: "Emburse cards") { get :index }

    expect(doc.at_css(".table-container table")).to be_present
  end
end

RSpec.describe EmburseCardRequestsController, type: :controller do
  include_context "admin old pages"

  it "renders in the admin shell, with the export as a header action" do
    doc = expect_in_shell(heading: "Emburse card requests") { get :index }

    expect(doc.at_css("#main a.btn[href='#{export_emburse_card_requests_path}']")).to be_present
    expect(doc.at_css(".table-container table")).to be_present
  end
end

RSpec.describe EmburseTransactionsController, type: :controller do
  include_context "admin old pages"

  it "renders in the admin shell" do
    transaction = create(:emburse_transaction, emburse_id: "abc123", state: "pending")

    doc = expect_in_shell(heading: "Emburse transactions") { get :index }

    expect(doc.at_css("a[href='#{edit_emburse_transaction_path(transaction)}']")).to be_present
    expect(doc.at_css(".table-container .table-footer")).to be_present
  end
end

RSpec.describe SponsorsController, type: :controller do
  include_context "admin old pages"

  before do
    allow_any_instance_of(Sponsor).to receive(:create_stripe_customer).and_return(true)
    allow_any_instance_of(Sponsor).to receive(:update_stripe_customer).and_return(true)
  end

  it "renders contacts in the admin shell" do
    sponsor = create(:sponsor)

    doc = expect_in_shell(heading: "Contacts") { get :index }

    expect(doc.at_css("a[href='#{sponsor_path(sponsor)}']")).to be_present
    expect(doc.at_css("a[href='#{new_sponsor_path}']")).to be_present
    expect(doc.at_css(".table-container td", text: sponsor.event.name)).to be_present
  end

  it "keeps an organization's contacts page out of the admin shell" do
    sponsor = create(:sponsor)

    get :event_index, params: { event_id: sponsor.event.slug }

    expect(response).to have_http_status(:ok)
    expect(admin_shell?).to be(false)
  end
end

RSpec.describe BankAccountsController, type: :controller do
  include_context "admin old pages"

  it "renders in the admin shell, with a styled Begin button and the link form" do
    create(:bank_account, name: "Main account")

    doc = expect_in_shell(heading: "Link a bank account") { get :new }

    expect(doc.at_css("form#authForm")["action"]).to eq("/bank_accounts")
    expect(doc.at_css("form#authForm input[name='auth[public_token]']")).to be_present
    expect(doc.at_css("button#linkButton.btn[type=button]")).to be_present
  end
end

RSpec.describe UsersController, type: :controller do
  include_context "admin old pages"

  let_it_be(:user) { create(:user, full_name: "Orpheus Dinosaur") }

  # Every form on the page that acts on the user, as [method, action, fields].
  def user_forms(doc, user)
    doc.css("form").filter_map do |form|
      action = form["action"].to_s
      next unless action.start_with?("/users/#{user.to_param}")

      method = (form.at_css("input[name=_method]")&.[]("value") || form["method"] || "get").downcase
      names = form.css("input, select, textarea").filter_map { |i| i["name"] unless i["name"].blank? || i["name"].in?(%w[authenticity_token _method commit button]) }
      [method, action, names.uniq.sort]
    end
  end

  describe "#edit_admin" do
    it "renders in the admin shell, with the user's forms" do
      doc = expect_in_shell(heading: user.name) { get :edit_admin, params: { id: user.id } }

      expect(user_forms(doc, user)).to include(["patch", user_path(user), include("user[locked]")])
      expect(doc.at_css("#main a[href='#{edit_user_path(user)}']")).to be_present
      expect(doc.at_css("#main a[href='#{impersonate_user_path(user.id)}'][data-turbo-method=post]")).to be_present
      expect(doc.at_css("#main div.admin-tools")).to be_nil # the old yellow admin_tool boxes
    end

    it "renders a superadmin's limit form" do
      admin.update!(access_level: :superadmin)

      doc = expect_in_shell(heading: user.name) { get :edit_admin, params: { id: user.id } }

      expect(user_forms(doc, user).map(&:second)).to include(update_admin_transfer_limit_user_path(user))
    end

    it "renders just its frame, with the actions and a red Impersonate, for the admin popover" do
      request.headers["Turbo-Frame"] = "user_admin_#{user.id}"

      get :edit_admin, params: { id: user.id }

      expect(response).to have_http_status(:ok)
      expect(frame_layout?).to be(true)
      frame = page.at_css("turbo-frame#user_admin_#{user.id}")
      expect(frame).to be_present
      expect(frame.at_css("a.btn[href='#{impersonate_user_path(user.id)}']")).to be_present
      expect(frame.at_css("input[name='user[locked]']")).to be_present
    end

    it "renders your own admin settings in the admin shell, with the pretend toggle" do
      get :edit_admin, params: { id: admin.id }

      expect(response).to have_http_status(:ok)
      expect(admin_shell?).to be(true)
      expect(page.at_css("input[name='user[pretend_is_not_admin]']")).to be_present
      expect(page.at_css("#main a[href='#{my_settings_path}']")).to be_present
    end

    it "keeps the settings layout for an admin pretending not to be one, with only the pretend toggle" do
      admin.update!(pretend_is_not_admin: true)

      get :edit_admin, params: { id: admin.id }

      expect(response).to have_http_status(:ok)
      expect(admin_shell?).to be(false)
      expect(page.at_css("turbo-frame#settings form[action='#{user_path(admin)}'] input[name='user[pretend_is_not_admin]']")).to be_present
      expect(page.at_css("input[name='user[locked]']")).to be_nil
      expect(page.at_css("turbo-frame#admin_details")).to be_nil
    end

    it "keeps the other settings pages out of the admin shell" do
      get :edit, params: { id: user.id }

      expect(response).to have_http_status(:ok)
      expect(admin_shell?).to be(false)
    end
  end

  describe "admin details frames" do
    it "renders the details frame with tables" do
      create(:organizer_position, user:, event: create(:event, name: "Hack Club HQ"))
      request.headers["Turbo-Frame"] = "admin_details"

      get :admin_details, params: { id: user.id }
      expect(frame_layout?).to be(true)
      expect(page.at_css("turbo-frame#admin_details .admin-tools")).to be_nil
      expect(page.at_css("turbo-frame#admin_details .table-container td", text: "Hack Club HQ")).to be_present
      %w[missing_receipts stripe_cards stripe_transactions emburse_cards invoices reimbursement_reports check_deposits
         increase_checks lob_checks ach_transfers disbursements payments].each do |frame|
        expect(page.at_css("turbo-frame#admin_details_#{frame}[src]")).to be_present
      end
    end

    {
      admin_details_ach_transfers: "No ACH transfers",
      admin_details_check_deposits: "No check deposits",
      admin_details_disbursements: "No disbursements",
      admin_details_emails: "No emails sent",
      admin_details_emburse_cards: "No emburse cards",
      admin_details_increase_checks: "No increase checks",
      admin_details_invoices: "No invoices",
      admin_details_lob_checks: "No lob checks",
      admin_details_missing_receipts: "No missing receipts",
      admin_details_payments: "No payments received",
      admin_details_reimbursement_reports: "No reimbursement reports",
      admin_details_stripe_cards: "No stripe cards",
      admin_details_stripe_transactions: "Stripe transactions",
    }.each do |action, text|
      it "renders the #{action} frame" do
        request.headers["Turbo-Frame"] = action.to_s

        get action, params: { id: user.id }
        expect(response).to have_http_status(:ok)
        expect(frame_layout?).to be(true)
        expect(page.at_css("turbo-frame##{action}")).to be_present
        expect(page.at_css("turbo-frame##{action} h3.eyebrow")).to be_present
        expect(page.at_css("turbo-frame##{action} .admin-tools")).to be_nil
        expect(page.text).to include(text)
      end
    end

    it "lists records in a table with a footer" do
      create(:stripe_card, :with_stripe_id, stripe_cardholder: create(:stripe_cardholder, user:))
      request.headers["Turbo-Frame"] = "admin_details_stripe_cards"

      get :admin_details_stripe_cards, params: { id: user.id }

      expect(page.at_css("turbo-frame#admin_details_stripe_cards .table-container tbody tr")).to be_present
      expect(page.at_css("turbo-frame#admin_details_stripe_cards .table-footer")).to be_present
    end
  end
end

RSpec.describe AdminController, type: :controller do
  include_context "admin old pages"

  describe "#audit" do
    before do
      allow(StripeService::Topup).to receive(:list).and_return({ data: [{ amount: 12_345, status: "succeeded", created: 1.day.ago.to_i, description: "Weekly top-up" }] })
    end

    it "lists top-ups in a table" do
      doc = expect_in_shell(heading: "Audit") { get :audit }

      expect(doc.at_css(".table-container td", text: "Weekly top-up")).to be_present
      expect(doc.at_css(".table-container td", text: "$123.45")).to be_present
    end
  end

  describe "#email" do
    let(:message) { Ahoy::Message.create!(user: admin, to: admin.email, subject: "Upload a receipt", mailer: "ReceiptMailer#reminder", sent_at: 1.hour.ago) }

    it "titles the page without the old offsets" do
      doc = expect_in_shell(heading: "Upload a receipt") { get :email, params: { message_id: message.id } }

      iframe = doc.at_css("turbo-frame##{ActionView::RecordIdentifier.dom_id(message)} iframe")
      expect(iframe[:src]).to be_present
      expect(iframe[:class].to_s).not_to include("-mt-8")
      expect(doc.at_css("#main a[href='#{emails_admin_index_path(user_id: admin.id)}']")).to be_present
    end

    it "renders just the frame's iframe for the emails popover" do
      request.headers["Turbo-Frame"] = ActionView::RecordIdentifier.dom_id(message)

      get :email, params: { message_id: message.id }

      expect(page.at_css("turbo-frame##{ActionView::RecordIdentifier.dom_id(message)} iframe[sandbox]")).to be_present
    end
  end

  describe "#referral_programs" do
    it "puts each program's links in a table container" do
      program = Referral::Program.create!(name: "Fall campaign", creator: admin)
      program.links.create!(name: "Reddit", creator: admin)

      get :referral_programs

      expect(page.at_css(".card .table-container table td", text: "Reddit")).to be_present
    end
  end

  describe "#merchant_memo_check" do
    let(:merchants) { (1..3).to_h { |i| ["network_#{i}", { name: "Merchant #{i}" }] } }

    before { allow(YellowPages::Merchant).to receive(:merchants).and_return(merchants) }

    it "pages the merchants" do
      get :merchant_memo_check, params: { per: 2 }
      expect(page_heading).to eq("Merchant memo check")
      expect(page.css(".table-container tbody tr").size).to eq(2)
      expect(page.at_css(".table-footer").text).to include("3")

      get :merchant_memo_check, params: { per: 2, page: 2 }
      expect(page.css(".table-container tbody tr").map { |tr| tr.at_css("td").text.squish }).to eq(["Merchant 3 network_3"])
    end
  end

  describe "#bank_accounts" do
    it "moves the link button into the header actions" do
      create(:bank_account, name: "Main account")

      get :bank_accounts

      expect(page.at_css("#main > div:first-child a.btn[href='#{new_bank_account_path}']")).to be_present
      expect(page.at_css(".table-footer").text).to include("1 bank account")
    end
  end

  describe "#fee_revenues" do
    it "shows the uncharged balance as a header action" do
      get :fee_revenues

      expect(page.at_css("#main > div:first-child .badge").text).to include("Uncharged fee balance")
      expect(page.css("#main hr")).to be_empty
    end
  end

  describe "#unknown_merchants" do
    it "links YellowPages from the header actions" do
      Rails.cache.write("admin_unknown_merchants", [])

      get :unknown_merchants

      expect(page.at_css("#main > div:first-child a.btn[href='https://github.com/hackclub/yellow_pages']")).to be_present
    ensure
      Rails.cache.delete("admin_unknown_merchants")
    end
  end
end
