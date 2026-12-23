# frozen_string_literal: true

require "rails_helper"

# Admin pages that were still on the old UI: the "Old tools" in the admin
# sidebar, a user's admin settings and details, and a few AdminController
# pages. With the redesign flag on they render in the admin shell; with it
# off, exactly as before.
#
# See app/controllers/concerns/admin/sidebar_shell.rb.
RSpec.shared_context "admin old pages" do
  include SessionSupport
  render_views

  let_it_be(:admin) { create(:user, :make_admin) }
  def page
    Nokogiri::HTML(response.body)
  end

  before { create_session(admin, verified: true) }

  def with_redesign(enabled)
    enabled ? Flipper.enable(Admin::SidebarLayout::FLAG, admin) : Flipper.disable(Admin::SidebarLayout::FLAG)
  end

  def admin_shell?
    page.at_css("main.admin-app").present?
  end

  def page_heading
    page.at_css("#main h2")&.text&.squish
  end

  # Renders the page with the flag off, then on, checking it's in the admin
  # shell only with the flag on. Yields the page each time.
  def expect_in_shell_only_with_redesign(heading:)
    with_redesign(false)
    yield
    expect(response).to have_http_status(:ok)
    expect(admin_shell?).to be(false)
    before = page

    with_redesign(true)
    yield
    expect(response).to have_http_status(:ok)
    expect(admin_shell?).to be(true)
    expect(page_heading).to eq(heading)
    expect(page.css("#main h1")).to be_empty

    [before, page]
  end
end

RSpec.describe GSuiteAccountsController, type: :controller do
  include_context "admin old pages"

  it "renders the accounts in the admin shell only with the redesign" do
    under_review = create(:g_suite_account, accepted_at: nil)
    accepted = create(:g_suite_account)

    before, after = expect_in_shell_only_with_redesign(heading: "Google Workspace accounts") { get :index }

    [before, after].each do |doc|
      expect(doc.css("a[href='#{edit_g_suite_account_path(under_review)}']").size).to eq(2)
      expect(doc.at_css("a[href='#{edit_g_suite_account_path(accepted)}']")).to be_present
    end
    expect(after.at_css(".table-container .table-footer")).to be_present
  end
end

RSpec.describe EmburseCardsController, type: :controller do
  include_context "admin old pages"

  it "renders in the admin shell only with the redesign" do
    _, after = expect_in_shell_only_with_redesign(heading: "Emburse cards") { get :index }

    expect(after.at_css(".table-container table")).to be_present
  end
end

RSpec.describe EmburseCardRequestsController, type: :controller do
  include_context "admin old pages"

  it "renders in the admin shell only with the redesign, with the export as a header action" do
    before, after = expect_in_shell_only_with_redesign(heading: "Emburse card requests") { get :index }

    expect(before.at_css("a[href='#{export_emburse_card_requests_path}']")).to be_present
    expect(after.at_css("#main a.btn[href='#{export_emburse_card_requests_path}']")).to be_present
    expect(after.at_css(".table-container table")).to be_present
  end
end

RSpec.describe EmburseTransactionsController, type: :controller do
  include_context "admin old pages"

  it "renders in the admin shell only with the redesign" do
    transaction = create(:emburse_transaction, emburse_id: "abc123", state: "pending")

    before, after = expect_in_shell_only_with_redesign(heading: "Emburse transactions") { get :index }

    [before, after].each do |doc|
      expect(doc.at_css("a[href='#{edit_emburse_transaction_path(transaction)}']")).to be_present
    end
    expect(after.at_css(".table-container .table-footer")).to be_present
  end
end

RSpec.describe SponsorsController, type: :controller do
  include_context "admin old pages"

  before do
    allow_any_instance_of(Sponsor).to receive(:create_stripe_customer).and_return(true)
    allow_any_instance_of(Sponsor).to receive(:update_stripe_customer).and_return(true)
  end

  it "renders contacts in the admin shell only with the redesign" do
    sponsor = create(:sponsor)

    before, after = expect_in_shell_only_with_redesign(heading: "Contacts") { get :index }

    [before, after].each do |doc|
      expect(doc.at_css("a[href='#{sponsor_path(sponsor)}']")).to be_present
      expect(doc.at_css("a[href='#{new_sponsor_path}']")).to be_present
    end
    expect(after.at_css(".table-container td", text: sponsor.event.name)).to be_present
  end

  it "keeps an organization's contacts page out of the admin shell" do
    with_redesign(true)
    sponsor = create(:sponsor)

    get :event_index, params: { event_id: sponsor.event.slug }

    expect(response).to have_http_status(:ok)
    expect(admin_shell?).to be(false)
  end
end

RSpec.describe BankAccountsController, type: :controller do
  include_context "admin old pages"

  it "renders in the admin shell only with the redesign, with a styled Begin button and the same form" do
    create(:bank_account, name: "Main account")

    before, after = expect_in_shell_only_with_redesign(heading: "Link a bank account") { get :new }

    fields = ->(doc) { doc.css("form#authForm input, form#authForm select").map { |i| i["name"] }.reject { |n| n == "authenticity_token" }.sort }
    expect(fields.call(after)).to eq(fields.call(before))
    expect(after.at_css("form#authForm")["action"]).to eq(before.at_css("form#authForm")["action"])
    expect(after.at_css("button#linkButton.btn[type=button]")).to be_present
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
    it "renders in the admin shell only with the redesign, submitting the same forms" do
      before, after = expect_in_shell_only_with_redesign(heading: user.name) { get :edit_admin, params: { id: user.id } }

      expect(user_forms(after, user)).to match_array(user_forms(before, user))
      expect(user_forms(after, user)).to include(["patch", user_path(user), include("user[locked]")])
      expect(after.at_css("#main a[href='#{edit_user_path(user)}']")).to be_present
      expect(after.at_css("#main a[href='#{impersonate_user_path(user.id)}'][data-turbo-method=post]")).to be_present
      expect(after.at_css("#main div.admin-tools")).to be_nil # the old yellow admin_tool boxes
    end

    it "renders a superadmin's limit form the same way in both layouts" do
      admin.update!(access_level: :superadmin)

      before, after = expect_in_shell_only_with_redesign(heading: user.name) { get :edit_admin, params: { id: user.id } }

      expect(user_forms(after, user)).to match_array(user_forms(before, user))
      expect(user_forms(after, user).map(&:second)).to include(update_admin_transfer_limit_user_path(user))
    end

    it "renders just its frame, with the actions and a red Impersonate, for the admin popover" do
      with_redesign(true)
      request.headers["Turbo-Frame"] = "user_admin_#{user.id}"

      get :edit_admin, params: { id: user.id }

      expect(response).to have_http_status(:ok)
      expect(admin_shell?).to be(false)
      frame = page.at_css("turbo-frame#user_admin_#{user.id}")
      expect(frame).to be_present
      expect(frame.at_css("a.btn[href='#{impersonate_user_path(user.id)}']")).to be_present
      expect(frame.at_css("input[name='user[locked]']")).to be_present
    end

    it "renders your own admin settings in the admin shell, with the pretend toggle" do
      with_redesign(true)

      get :edit_admin, params: { id: admin.id }

      expect(response).to have_http_status(:ok)
      expect(admin_shell?).to be(true)
      expect(page.at_css("input[name='user[pretend_is_not_admin]']")).to be_present
      expect(page.at_css("#main a[href='#{my_settings_path}']")).to be_present
    end

    it "keeps the settings layout for an admin pretending not to be one" do
      with_redesign(true)
      admin.update!(pretend_is_not_admin: true)

      get :edit_admin, params: { id: admin.id }

      expect(response).to have_http_status(:ok)
      expect(admin_shell?).to be(false)
      expect(page.at_css("input[name='user[pretend_is_not_admin]']")).to be_present
    end

    it "keeps the other settings pages out of the admin shell" do
      with_redesign(true)

      get :edit, params: { id: user.id }

      expect(response).to have_http_status(:ok)
      expect(admin_shell?).to be(false)
    end
  end

  describe "admin details frames" do
    it "renders the details frame with tables only with the redesign" do
      create(:organizer_position, user:, event: create(:event, name: "Hack Club HQ"))
      request.headers["Turbo-Frame"] = "admin_details"

      with_redesign(false)
      get :admin_details, params: { id: user.id }
      expect(page.at_css("turbo-frame#admin_details .admin-tools")).to be_present
      expect(page.at_css("turbo-frame#admin_details .table-container")).to be_nil

      with_redesign(true)
      get :admin_details, params: { id: user.id }
      expect(admin_shell?).to be(false)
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
      it "renders the #{action} frame in both layouts" do
        request.headers["Turbo-Frame"] = action.to_s

        with_redesign(false)
        get action, params: { id: user.id }
        expect(response).to have_http_status(:ok)
        expect(page.at_css("turbo-frame##{action}")).to be_present
        expect(page.text).to include(text)

        with_redesign(true)
        get action, params: { id: user.id }
        expect(response).to have_http_status(:ok)
        expect(page.at_css("turbo-frame##{action}")).to be_present
        expect(page.at_css("turbo-frame##{action} h3.eyebrow")).to be_present
        expect(page.at_css("turbo-frame##{action} .admin-tools")).to be_nil
        expect(page.text).to include(text)
      end
    end

    it "lists records in a table with a footer" do
      create(:stripe_card, :with_stripe_id, stripe_cardholder: create(:stripe_cardholder, user:))
      request.headers["Turbo-Frame"] = "admin_details_stripe_cards"
      with_redesign(true)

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

    it "lists top-ups in a table with the redesign" do
      before, after = expect_in_shell_only_with_redesign(heading: "Audit") { get :audit }

      expect(before.at_css("ul.list li").text).to include("$123.45")
      expect(after.at_css(".table-container td", text: "Weekly top-up")).to be_present
      expect(after.at_css(".table-container td", text: "$123.45")).to be_present
    end
  end

  describe "#email" do
    let(:message) { Ahoy::Message.create!(user: admin, to: admin.email, subject: "Upload a receipt", mailer: "ReceiptMailer#reminder", sent_at: 1.hour.ago) }

    it "titles the page and drops the old offsets with the redesign" do
      before, after = expect_in_shell_only_with_redesign(heading: "Upload a receipt") { get :email, params: { message_id: message.id } }

      expect(before.at_css("turbo-frame##{ActionView::RecordIdentifier.dom_id(message)} iframe")[:class]).to include("-mt-8")
      iframe = after.at_css("turbo-frame##{ActionView::RecordIdentifier.dom_id(message)} iframe")
      expect(iframe[:src]).to eq(before.at_css("turbo-frame##{ActionView::RecordIdentifier.dom_id(message)} iframe")[:src])
      expect(iframe[:class]).not_to include("-mt-8")
      expect(after.at_css("#main a[href='#{emails_admin_index_path(user_id: admin.id)}']")).to be_present
    end

    it "renders just the frame's iframe for the emails popover" do
      with_redesign(true)
      request.headers["Turbo-Frame"] = ActionView::RecordIdentifier.dom_id(message)

      get :email, params: { message_id: message.id }

      expect(page.at_css("turbo-frame##{ActionView::RecordIdentifier.dom_id(message)} iframe[sandbox]")).to be_present
    end
  end

  describe "#referral_programs" do
    it "puts each program's links in a table container" do
      program = Referral::Program.create!(name: "Fall campaign", creator: admin)
      program.links.create!(name: "Reddit", creator: admin)
      with_redesign(true)

      get :referral_programs

      expect(page.at_css(".card .table-container table td", text: "Reddit")).to be_present
    end
  end

  describe "#merchant_memo_check" do
    let(:merchants) { (1..3).to_h { |i| ["network_#{i}", { name: "Merchant #{i}" }] } }

    before { allow(YellowPages::Merchant).to receive(:merchants).and_return(merchants) }

    it "pages the merchants only with the redesign" do
      with_redesign(false)
      get :merchant_memo_check, params: { per: 2 }
      expect(page.css("tbody tr").size).to eq(3)

      with_redesign(true)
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
      with_redesign(true)

      get :bank_accounts

      expect(page.at_css("#main > div:first-child a.btn[href='#{new_bank_account_path}']")).to be_present
      expect(page.at_css(".table-footer").text).to include("1 bank account")
    end
  end

  describe "#fee_revenues" do
    it "shows the uncharged balance as a header action" do
      with_redesign(true)

      get :fee_revenues

      expect(page.at_css("#main > div:first-child .badge").text).to include("Uncharged fee balance")
      expect(page.css("#main hr")).to be_empty
    end
  end

  describe "#unknown_merchants" do
    it "links YellowPages from the header actions" do
      Rails.cache.write("admin_unknown_merchants", [])
      with_redesign(true)

      get :unknown_merchants

      expect(page.at_css("#main > div:first-child a.btn[href='https://github.com/hackclub/yellow_pages']")).to be_present
    ensure
      Rails.cache.delete("admin_unknown_merchants")
    end
  end
end
