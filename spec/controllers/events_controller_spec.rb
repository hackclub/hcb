# frozen_string_literal: true

require "rails_helper"
require "csv"

RSpec.describe EventsController do
  include SessionSupport

  def table_rows(body)
    Nokogiri::HTML5("<table><tbody>#{body}</tbody></table>").css("tr.sub-organization-row")
  end

  def table_row_names(body)
    table_rows(body).css(".sub-organization-row__title").map(&:text)
  end

  def money(cents)
    ApplicationController.helpers.render_money_amount(cents)
  end

  def dollars(cents)
    ApplicationController.helpers.render_money(cents)
  end

  def dom_id_for_balance(event)
    "event_balance_#{event.public_id}"
  end

  def table_container_rows(body)
    Nokogiri::HTML5(body).css("article.table-container tbody tr")
  end

  # Building a wire looks its BIC up at Column.
  def stub_column_institution_lookup
    stub_request(:get, /api\.column\.com\/institutions\//).to_return_json(status: 200, body: { country_code: "DE" })
  end

  # PayPal transfers currently fail validation on create (see the model), so
  # one has to be written without it.
  def create_paypal_transfer(event, recipient_name, recipient_email)
    PaypalTransfer.new(event:, user: create(:user), amount_cents: 10_00, memo: "PayPal transfer", payment_for: "Stickers", recipient_name:, recipient_email:).tap do |transfer|
      transfer.save!(validate: false)
    end
  end

  def create_wise_transfer(event, recipient_name, recipient_email)
    WiseTransfer.create!(
      event:,
      user: create(:user),
      amount_cents: 100_00,
      currency: "GBP",
      recipient_country: "GB",
      recipient_name:,
      recipient_email:,
      payment_for: "Speaker fee",
      recipient_birthday: "01/15/1990",
      # Set so the after_create hook skips generate_quote!, which would
      # otherwise reach for a live exchange rate.
      quoted_usd_amount_cents: 130_00,
      usd_amount_cents: 130_00
    )
  end

  # Recipient emails are never rendered on the transfers and payments pages,
  # so a search that matched on them would confirm to any visitor of a public
  # organization that a given address was paid. `recipients` maps a label to
  # the `[name, email]` of a record the including context has created.
  shared_examples "a recipient search that only matches emails for organizers" do |action, recipients|
    context "as a signed out visitor" do
      recipients.each do |label, (name, email)|
        it "matches a #{label} by recipient name" do
          get(action, params: { event_id: event.slug, q: name })

          expect(response).to have_http_status(:ok)
          rows = table_container_rows(response.body)
          expect(rows.size).to eq(1)
          expect(rows.first.text).to include(name)
          expect(response.body).not_to include(email)
        end

        it "does not match a #{label} by recipient email" do
          get(action, params: { event_id: event.slug, q: email })

          expect(response).to have_http_status(:ok)
          expect(table_container_rows(response.body)).to be_empty
        end
      end
    end

    context "as an organizer" do
      before { sign_in_organizer_of(event) }

      recipients.each do |label, (name, email)|
        it "matches a #{label} by recipient email" do
          get(action, params: { event_id: event.slug, q: email })

          expect(response).to have_http_status(:ok)
          rows = table_container_rows(response.body)
          expect(rows.size).to eq(1)
          expect(rows.first.text).to include(name)
        end
      end
    end
  end

  def sign_in_organizer_of(event)
    organizer = create(:user)
    create(:organizer_position, user: organizer, event:)
    create_session(organizer, verified: true)
  end

  def fund(event, cents)
    create(:canonical_event_mapping, canonical_transaction: create(:canonical_transaction, amount_cents: cents), event:)
  end

  # XLSX files are zip archives; cell text lives in the shared strings table.
  def xlsx_entry(body, entry)
    Zip::File.open_buffer(StringIO.new(body)).read(entry)
  end

  def xlsx_strings(body)
    Nokogiri::XML(xlsx_entry(body, "xl/sharedStrings.xml")).css("si").map(&:text)
  end

  describe "#index" do
    before do
      # This is required since creating event configs creates a monthly announcement for the event authored by the system user
      allow(User).to receive(:system_user).and_return(create(:user, email: User::SYSTEM_USER_EMAIL))
    end

    it "renders a list of the user's events as json" do
      user = create(:user)

      event1 = create(:event, name: "Event 1")
      create(:organizer_position, user:, event: event1, sort_index: 2)

      event2 = create(:event, name: "Event 2", demo_mode: true)
      create(:organizer_position, user:, event: event2, sort_index: 1)
      event2.create_config!(subevent_plan: Event::Plan::Standard)
      logo_path = Rails.root.join("app/assets/images/logo-production.png")
      event2.logo.attach(io: File.open(logo_path), filename: "logo.png", content_type: "image/png")

      create_session(user, verified: true)

      get(:index, format: :json)

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq(
        [
          {
            "name"      => "Event 2",
            "slug"      => "event-2",
            "logo"      => Rails.application.routes.url_helpers.url_for(event2.logo),
            "demo_mode" => true,
            "member"    => true,
            "features"  => { "card_grants" => false, "subevents" => true },
          },
          {
            "name"      => "Event 1",
            "slug"      => "event-1",
            "logo"      => "none",
            "demo_mode" => false,
            "member"    => true,
            "features"  => { "card_grants" => false, "subevents" => false },
          }
        ]
      )
    end

    it "includes all events if the user is an admin" do
      user = create(:user, :make_admin)

      event1 = create(:event, name: "Event 1")
      create(:organizer_position, user:, event: event1, sort_index: 2)

      event2 = create(:event, name: "Event 2", demo_mode: true)
      event2.create_config!(subevent_plan: Event::Plan::Standard)
      logo_path = Rails.root.join("app/assets/images/logo-production.png")
      event2.logo.attach(io: File.open(logo_path), filename: "logo.png", content_type: "image/png")

      create_session(user, verified: true)

      get(:index, format: :json)

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq(
        [
          {
            "name"      => "Event 1",
            "slug"      => "event-1",
            "logo"      => "none",
            "demo_mode" => false,
            "member"    => true,
            "features"  => { "card_grants" => false, "subevents" => false },
          },
          {
            "name"      => "Event 2",
            "slug"      => "event-2",
            "logo"      => Rails.application.routes.url_helpers.url_for(event2.logo),
            "demo_mode" => true,
            "member"    => false,
            "features"  => { "card_grants" => false, "subevents" => true },
          },
        ]
      )
    end
  end

  describe "choosing an organization for a page (/org/...)" do
    render_views

    let(:user) { create(:user) }
    let(:markup_name) { "Seas <img src=https://example.com/t.gif> <b class=fixed>BOLD</b>" }

    # Members can't see account numbers, so these organizations are unavailable.
    def join_organization(name, role: :member)
      create(:event, name:).tap { |event| create(:organizer_position, user:, event:, role:) }
    end

    def expect_unavailable_organizations(events)
      get(:account_number, params: { id: "org" })

      expect(response).to have_http_status(:ok)
      paragraph = Nokogiri::HTML5(response.body).css("p").find { |p| p.text.include?("not have access to this page") }
      links = paragraph.css("a")
      expect(links.map { |link| [link.text, link["href"]] }).to match_array(events.map { |event| [event.name, event_path(event)] })
      expect(paragraph.css("*").size).to eq(links.size)
      expect(paragraph.text.squish).to end_with("not have access to this page: #{links.map(&:text).to_sentence}")
    end

    before { create_session(user, verified: true) }

    it "shows the names of unavailable organizations as text when none are available" do
      events = [join_organization(markup_name), join_organization("Salt & Pepper")]

      expect_unavailable_organizations(events)
    end

    it "shows the names of unavailable organizations as text next to available ones" do
      join_organization("Available Organization", role: :manager)
      events = [join_organization(markup_name), join_organization("Salt & Pepper")]

      expect_unavailable_organizations(events)
      expect(response.body).to include("You are also in 2 other organizations")
    end
  end

  describe "#show" do
    render_views

    let(:organizer) { create(:user) }
    let(:event) { create(:event) }

    before do
      create(:organizer_position, user: organizer, event:)
      create_session(organizer, verified: true)
    end

    it "offers a transfer when the org isn't in the payments rollout" do
      get(:show, params: { id: event.slug })

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Transfer money")
      expect(response.body).not_to include("Send a payment")
    end

    it "keeps offering a payment when an org with a payment has left the rollout" do
      create(:payment, payee: create(:payee, event:))

      get(:show, params: { id: event.slug })

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Send a payment")
      expect(response.body).not_to include("Transfer money")
    end
  end

  describe "#transfers" do
    render_views

    it "lists outgoing disbursements as Disbursement::Outgoing and renders the recipient org" do
      organizer = create(:user)
      event = create(:event, :with_positive_balance)
      create(:organizer_position, user: organizer, event:)

      recipient = create(:event, name: "Receiving Organization")
      # The list links each transfer to its ledger item, which a disbursement
      # gets from the pending transaction DisbursementService::Create imports.
      DisbursementService::Create.new(
        name: "Shared pizza",
        amount: "10.00",
        requested_by_id: organizer.id,
        source_event_id: event.id,
        destination_event_id: recipient.id,
        transfer_type: "transfer"
      ).run

      create_session(organizer, verified: true)

      get(:transfers, params: { event_id: event.slug })

      expect(response).to have_http_status(:ok)
      # The recipient-org name only renders in the `is_a?(Disbursement::Outgoing)`
      # branch, so its presence proves @disbursements are Outgoing lenses and the
      # branch renders the destination event.
      expect(response.body).to include("Receiving Organization")
    end

    context "when searching recipients" do
      let_it_be(:event) { create(:event, :with_positive_balance, plan_type: Event::Plan::Standard, is_public: true) }

      before do
        stub_column_institution_lookup
        create(:wire, event:, recipient_name: "Wanda Wire", recipient_email: "wanda.wire@example.com")
        create_paypal_transfer(event, "Paula Paypal", "paula.paypal@example.com")
        create_wise_transfer(event, "Wilma Wise", "wilma.wise@example.com")
      end

      include_examples "a recipient search that only matches emails for organizers", :transfers, {
        "wire"            => ["Wanda Wire", "wanda.wire@example.com"],
        "PayPal transfer" => ["Paula Paypal", "paula.paypal@example.com"],
        "Wise transfer"   => ["Wilma Wise", "wilma.wise@example.com"],
      }
    end
  end

  describe "#ledger" do
    render_views

    let_it_be(:admin) { create(:user, :make_admin) }
    let_it_be(:event) { create(:event) }

    before { create_session(admin, verified: true) }

    context "when viewing the ledger" do
      it "renders the new ledger" do
        get(:ledger, params: { event_id: event.slug })

        expect(response).to have_http_status(:ok)
      end

      # Receipt and comment changes stream fresh counts into this element
      it "wraps each row's badges in an element that streams can target" do
        hcb_code = create(:canonical_pending_transaction, event:, amount_cents: -1000).local_hcb_code
        create(:comment, commentable: hcb_code.ledger_item)

        get(:ledger, params: { event_id: event.slug })

        badges = Nokogiri::HTML5(response.body).at_css("tr.transaction ##{ActionView::RecordIdentifier.dom_id(hcb_code.ledger_item, :badges)}")
        expect(badges).to be_present
        expect(badges.at_css(".list-badge[aria-label='1 comment']")).to be_present
      end

      # The maximum_amount filter used to compile to a malformed `$and` query
      # that raised Ledger::Query::Error inside the action (only authorization
      # errors were rescued), 500ing the page. Amount-range filtering itself is covered in
      # the query spec.
      it "accepts the maximum_amount filter without raising" do
        item = create(:ledger_item, amount_cents: 100, datetime: Time.current)
        Ledger::Mapping.create!(ledger: event.ledger, ledger_item: item, on_primary_ledger: true)

        get(:ledger, params: { event_id: event.slug, maximum_amount: 500 })

        expect(response).to have_http_status(:ok)
      end

      it "offers the members and anyone who authored a transaction in the user filter, by name" do
        create(:organizer_position, user: create(:user, full_name: "Zed Member"), event:)
        item = create(:ledger_item, datetime: Time.current)
        Ledger::Mapping.create!(ledger: event.ledger, ledger_item: item, on_primary_ledger: true)
        item.update_columns(author_id: create(:user, full_name: "Abe Former").id)

        # The user tab loads from #users_filter
        get(:users_filter, params: { event_id: event.slug })

        users = Nokogiri::HTML5(response.body).css("turbo-frame#users_filter a").map { |link| link.text.squish }
        expect(users).to eq(["Abe Former", "Zed Member"])
      end

      # The default status filter hides declined/failed/rejected/canceled/
      # released items, but a non-zero amount should trump that: e.g. a
      # declined card charge that still posted a partial hold must still show.
      #
      # `status`/`amount_cents`/`memo` are derived columns recalculated by
      # Ledger::Item#refresh! (triggered by Ledger::Mapping's after_commit)
      # whenever a bare, unlinked item is created or mapped — `memo` in
      # particular falls back to custom_memo/system_memo/fallback_memo, so the
      # factory's plain `memo:` gets overwritten. Set `custom_memo` so it
      # survives refresh, and set status/amount_cents via update_columns
      # (bypasses callbacks) after mapping, to simulate a real
      # declined-but-moved-money item.
      it "shows a non-settled item with a non-zero amount, but hides one with a zero amount" do
        moved_money = create(:ledger_item, custom_memo: "Declined but moved money", datetime: Time.current)
        Ledger::Mapping.create!(ledger: event.ledger, ledger_item: moved_money, on_primary_ledger: true)
        moved_money.update_columns(status: "declined", amount_cents: 500, ct_count: 1)

        no_money_moved = create(:ledger_item, custom_memo: "Declined with no amount", datetime: Time.current)
        Ledger::Mapping.create!(ledger: event.ledger, ledger_item: no_money_moved, on_primary_ledger: true)
        no_money_moved.update_columns(status: "declined", amount_cents: 0, ct_count: 1)

        get(:ledger, params: { event_id: event.slug })

        expect(response.body).to include("Declined but moved money")
        expect(response.body).not_to include("Declined with no amount")
      end

      context "receipt drag and drop" do
        let_it_be(:hcb_code) { create(:canonical_pending_transaction, event:, amount_cents: -1000).local_hcb_code }

        def ledger_row
          Nokogiri::HTML5(response.body).at_css("tr.transaction")
        end

        it "makes ledger rows a drop target for receipts on the item" do
          get(:ledger, params: { event_id: event.slug })

          item = hcb_code.reload.ledger_item
          row = ledger_row
          expect(row["data-controller"]).to eq("file-drop")
          expect(row["data-file-drop-receiptable-value"]).to eq("Ledger::Item:#{item.id}")

          form = row.at_css("form[data-file-drop-target='form']")
          expect(form["action"]).to eq(receipts_path)
          expect(form.at_css("input[name='receiptable_type']")["value"]).to eq("Ledger::Item")
          expect(form.at_css("input[name='receiptable_id']")["value"]).to eq(item.id.to_s)
        end

        it "doesn't make ledger rows a drop target for users who can't upload receipts" do
          reader = create(:user)
          create(:organizer_position, event:, user: reader, role: :reader)
          create_session(reader, verified: true)

          get(:ledger, params: { event_id: event.slug })

          row = ledger_row
          expect(row).to be_present
          expect(row["data-controller"]).to be_nil
          expect(row.at_css("form[data-file-drop-target='form']")).to be_nil
        end
      end
    end
  end

  describe "#balance_transactions" do
    render_views

    let_it_be(:admin) { create(:user, :make_admin) }
    let_it_be(:event) { create(:event) }

    before { create_session(admin, verified: true) }

    # Bare ledger items have no transactions behind them, and Ledger::Query
    # drops those; ct_count marks them as having moved money. The refresh! a
    # mapping triggers recomputes datetime, so it's set afterwards, while
    # custom_memo survives it (see "#ledger").
    def map_item(ledger, memo:, datetime: Time.current)
      item = create(:ledger_item, custom_memo: memo)
      Ledger::Mapping.create!(ledger:, ledger_item: item, on_primary_ledger: true)
      item.update_columns(ct_count: 1, datetime:)
      item
    end

    it "lists the organization's ledger items, linked to their popover" do
      item = map_item(event.ledger, memo: "Stickers from StickerMule")
      map_item(create(:event).ledger, memo: "Another organization's item")

      get(:balance_transactions, params: { event_id: event.slug })

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Stickers from StickerMule")
      expect(response.body).not_to include("Another organization's item")

      row = Nokogiri::HTML5(response.body).at_css("a.homepage-transaction")
      expect(row["href"]).to eq(ledger_item_path(item))
      expect(row["data-popover-frame-id"]).to eq(item.public_id)
    end

    it "shows only the six newest items" do
      7.times { |i| map_item(event.ledger, memo: "Item #{i}", datetime: i.days.ago) }

      get(:balance_transactions, params: { event_id: event.slug })

      memos = Nokogiri::HTML5(response.body).css("a.homepage-transaction span.truncate").map(&:text)
      expect(memos).to eq((0..5).map { |i| "Item #{i}" })
    end
  end

  describe "#transactions" do
    let_it_be(:admin) { create(:user, :make_admin) }
    let_it_be(:event) { create(:event) }

    before { create_session(admin, verified: true) }

    context "when the organizer has not opted into the new ledger" do
      it "renders the classic transactions page" do
        get(:transactions, params: { event_id: event.slug })

        expect(response).to have_http_status(:ok)
      end
    end

    context "when the organization is public" do
      render_views

      it "emits only the organization's Open Graph image" do
        public_event = create(:event, is_public: true)

        get(:transactions, params: { event_id: public_event.slug })

        images = Nokogiri::HTML5(response.body).css("meta[property='og:image']").map { |tag| tag["content"] }
        expect(images).to eq(["https://hcb-og.hackclub.com/api/embeds/#{public_event.slug}"])
      end
    end
  end

  describe "#team", versioning: true do
    render_views

    let_it_be(:event) { create(:event) }
    let_it_be(:admin) { create(:user, :make_admin) }

    before { create_session(admin, verified: true) }

    it "shows who removed a previous member when there was no deletion request" do
      removed = create(:user, full_name: "Removed Organizer")
      remover = create(:user, full_name: "Removing Manager")
      position = create(:organizer_position, event:, user: removed)
      PaperTrail.request(whodunnit: remover.id) { position.destroy! }

      get(:team, params: { event_id: event.slug })

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Removed Organizer")
      expect(response.body).to match(/was removed .* ago\s*by Removing Manager/m)
    end

    it "names a previous member who removed themselves" do
      removed = create(:user, full_name: "Departed Organizer")
      position = create(:organizer_position, event:, user: removed)
      PaperTrail.request(whodunnit: removed.id) { position.destroy! }

      get(:team, params: { event_id: event.slug })

      expect(response).to have_http_status(:ok)
      expect(response.body).to match(/was removed .* ago\s*by Departed Organizer/m)
    end

    it "shows a removal request as pending, not a remove button, while it's assigned to an admin" do
      position = create(:organizer_position, event:, role: :member)
      OrganizerPositionDeletionRequest.create!(organizer_position: position, submitted_by: position.user, reason: "Leaving", assignee: admin)
      create_session(position.user, verified: true)

      get(:team, params: { event_id: event.slug })

      expect(response.body).to include("Pending removal request")
      expect(response.body).not_to include("Remove user from organization")
    end

    it "prefers the deletion request's context when there is one" do
      removed = create(:user, full_name: "Requested Organizer")
      submitter = create(:user, full_name: "Requesting Manager")
      position = create(:organizer_position, event:, user: removed)
      request = OrganizerPositionDeletionRequest.create!(organizer_position: position, submitted_by: submitter, reason: "Left the club")
      PaperTrail.request(whodunnit: admin.id) do
        position.destroy!
        request.close(admin)
      end

      get(:team, params: { event_id: event.slug })

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("at the request of Requesting Manager")
    end
  end

  describe "#edit" do
    render_views

    describe "the two-factor authentication requirement preview" do
      let(:event) { create(:event, name: "Hack Club HQ") }

      it "escapes the organization name in the card" do
        event.update!(name: "Hack Club <img src=x onerror=alert(1)>")
        member = create(:user)
        create(:organizer_position, user: member, event:, role: :member)
        create_session(member, verified: true)

        get(:edit, params: { id: event.slug, tab: "features" })

        expect(response.body).to include("Require every member of Hack Club &lt;img src=x onerror=alert(1)&gt; to enable")
        expect(response.body).not_to include("<img src=x onerror=alert(1)>")
      end

      it "lets a contract signee with two-factor authentication turn it on" do
        signee = create(:user, :with_two_factor_authentication)
        create(:organizer_position, user: signee, event:, role: :manager, is_signee: true)
        create_session(signee, verified: true)

        get(:edit, params: { id: event.slug, tab: "features" })
        page = Nokogiri::HTML5(response.body)

        button = page.at_css("#require-two-factor-authentication form[action='#{enable_feature_path(feature: :require_two_factor_authentication_2026_11_24, event_id: event.id)}'] button")
        expect(button).to be_present
        expect(button["disabled"]).to be_nil
        expect(button["data-turbo-confirm"]).to end_with("Require two-factor authentication?")
        expect(page.css("#require-two-factor-authentication .tooltipped")).to be_empty
      end

      it "disables the toggle for a manager who isn't a signee, and says why" do
        manager = create(:user, :with_two_factor_authentication)
        create(:organizer_position, user: manager, event:, role: :manager)
        create_session(manager, verified: true)

        get(:edit, params: { id: event.slug, tab: "features" })
        page = Nokogiri::HTML5(response.body)

        expect(page.at_css("#require-two-factor-authentication form button")["disabled"]).to be_present
        expect(page.at_css("#require-two-factor-authentication .tooltipped")["aria-label"]).to eq("Only a contract signee or HCB staff can change this setting.")
      end

      it "disables the toggle for a signee without two-factor authentication, and says why" do
        signee = create(:user)
        create(:organizer_position, user: signee, event:, role: :manager, is_signee: true)
        create_session(signee, verified: true)

        get(:edit, params: { id: event.slug, tab: "features" })
        page = Nokogiri::HTML5(response.body)

        expect(page.at_css("#require-two-factor-authentication form button")["disabled"]).to be_present
        expect(page.at_css("#require-two-factor-authentication .tooltipped")["aria-label"]).to eq("Enable two-factor authentication on your own account first.")
      end

      it "shows the deadline and warns members without two-factor authentication during the grace period" do
        member = create(:user)
        create(:organizer_position, user: member, event:, role: :member)
        require_two_factor_authentication!(event, at: Time.zone.parse("2026-11-24 12:00:00"))
        travel_to Time.zone.parse("2026-11-26 12:00:00")
        create_session(member, verified: true)

        get(:edit, params: { id: event.slug, tab: "features" })

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Required since <time")
        expect(response.body).to include('datetime="2026-11-24T12:00:00Z"')
        expect(response.body).to include("Enable two-factor authentication</a> before <time")
        expect(response.body).to include('datetime="2026-12-01T12:00:00Z"')
        expect(response.body).to include("can turn this off.")
        expect(response.body).to include("to keep your access.")
        expect(response.body).to include("Hack Club HQ requires two-factor authentication.")
      end

      it "treats a locked-out member of a transparent organization as a visitor" do
        event.update!(is_public: true)
        member = create(:user)
        teammate = create(:organizer_position, user: create(:user, email: "teammate@example.com"), event:, role: :member)
        create(:organizer_position, user: member, event:, role: :member)
        require_two_factor_authentication!(event, at: 8.days.ago)
        create_session(member, verified: true)

        get(:team, params: { event_id: event.slug })

        expect(response).to have_http_status(:ok)
        expect(response.body).not_to include(teammate.user.email)
        expect(response.body).to include("user@example.com")
      end

      it "shuts out members without two-factor authentication once the grace period is over" do
        member = create(:user)
        create(:organizer_position, user: member, event:, role: :member)
        require_two_factor_authentication!(event, at: 8.days.ago)
        create_session(member, verified: true)

        get(:edit, params: { id: event.slug, tab: "features" })

        expect(response).to redirect_to(settings_security_path)
        expect(flash[:error]).to eq("Hack Club HQ requires two-factor authentication. Enable it to get your access back.")
      end
    end

    # Creating, editing and deleting tags are member-level server side, so the
    # settings tab shouldn't present them as manager-only.
    it "lets a member manage tags from the settings tab" do
      member = create(:user)
      event = create(:event)
      create(:organizer_position, user: member, event:, role: :member)
      event.tags.create!(label: "Snacks", color: "muted", emoji: "🍕")
      create_session(member, verified: true)

      get(:edit, params: { id: event.slug, tab: "tags" })
      page = Nokogiri::HTML5(response.body)

      expect(page.css("#tags_settings input[name='label'][disabled]")).to be_empty
      expect(page.css("#tags_settings a[disabled]")).to be_empty
    end

    it "shows how donations will appear on donors' statements" do
      event = create(:event, name: "Hack Club Assemble 2026 Hackathon", short_name: "Assemble")
      sign_in_organizer_of(event)

      get(:edit, params: { id: event.slug, tab: "donations" })
      page = Nokogiri::HTML5(response.body)

      expect(page.css("#donations_settings strong").map(&:text)).to include("HCB* Assemble")
    end

    it "points to the donation page for changing the header image" do
      event = create(:event)
      sign_in_organizer_of(event)

      get(:edit, params: { id: event.slug, tab: "donations" })
      page = Nokogiri::HTML5(response.body)

      link = page.at_css("#donations_settings a[href='#{start_donation_donations_path(event)}']")
      expect(link).to be_present
      expect(link.parent.text).to include("header image")
    end

    it "labels the donation goal amount" do
      event = create(:event)
      sign_in_organizer_of(event)

      get(:edit, params: { id: event.slug, tab: "donations" })
      page = Nokogiri::HTML5(response.body)

      input = page.at_css("input[name='amount_cents']")
      expect(page.at_css("label[for='#{input["id"]}']").text).to include("Goal amount")
    end

    it "shows the organization's API ID on the integrations tab" do
      event = create(:event)
      sign_in_organizer_of(event)

      get(:edit, params: { id: event.slug, tab: "integrations" })
      page = Nokogiri::HTML5(response.body)

      expect(page.at_css("#organization_id")["value"]).to eq(event.public_id)
    end

    it "lists managers as reimbursement reviewers, letting parent organization managers be opted in" do
      manager = create(:user, full_name: "Morgan Manager")
      other_manager = create(:user, full_name: "Avery Lee")
      parent_manager = create(:user, full_name: "Parker Parent")
      parent = create(:event)
      event = create(:event, parent:)
      manager_position = create(:organizer_position, user: manager, event:, role: :manager)
      other_manager_position = create(:organizer_position, user: other_manager, event:, role: :manager)
      parent_position = create(:organizer_position, user: parent_manager, event: parent, role: :manager)

      reviewer_boxes = lambda do
        get(:edit, params: { id: event.slug, tab: "reimbursements" })
        Nokogiri::HTML5(response.body).css("#reimbursement_reviewer_options input[type=checkbox]").to_h do |box|
          [box["value"].to_i, { checked: box.has_attribute?("checked"), disabled: box.has_attribute?("disabled") }]
        end
      end

      create_session(manager, verified: true)

      expect(reviewer_boxes.call).to eq(
        manager_position.id       => { checked: true, disabled: false },
        other_manager_position.id => { checked: true, disabled: false },
        parent_position.id        => { checked: false, disabled: false }
      )

      manager_position.reimbursement_reviewer_opt_ins.destroy_all

      expect(reviewer_boxes.call[manager_position.id]).to eq(checked: false, disabled: false)
    end

    it "groups reimbursement reviewers by organization" do
      parent = create(:event, name: "Parent Org")
      event = create(:event, parent:, name: "Sub Org")
      manager_position = create(:organizer_position, event:, role: :manager)
      parent_position = create(:organizer_position, event: parent, role: :manager)
      create_session(parent_position.user, verified: true)

      get(:edit, params: { id: event.slug, tab: "reimbursements" })

      headings = Nokogiri::HTML5(response.body).css("#reimbursement_reviewer_options h4").map(&:text)
      expect(headings).to eq(["Managers of Sub Org", "Managers of Parent Org"])

      boxes = Nokogiri::HTML5(response.body).css("#reimbursement_reviewer_options input[type=checkbox]").to_h do |box|
        [box["value"].to_i, { checked: box.has_attribute?("checked"), disabled: box.has_attribute?("disabled") }]
      end
      expect(boxes).to eq(
        manager_position.id => { checked: true, disabled: false },
        parent_position.id  => { checked: false, disabled: false }
      )
    end

    it "hides the manager peer review toggle when the organization only has one eligible manager" do
      event = create(:event)
      manager = create(:user)
      member = create(:user)
      create(:organizer_position, user: manager, event:, role: :manager)
      create(:organizer_position, user: member, event:, role: :member)
      create_session(manager, verified: true)

      get(:edit, params: { id: event.slug, tab: "reimbursements" })

      checkbox = Nokogiri::HTML5(response.body).at_css("input[name='event[reimbursements_require_organizer_peer_review]']")
      expect(checkbox).to be_nil
    end

    it "shows the manager peer review toggle on a sub-organization when a parent organization provides another manager" do
      parent = create(:event)
      event = create(:event, parent:)
      manager = create(:user)
      parent_manager = create(:user)
      create(:organizer_position, user: manager, event:, role: :manager)
      create(:organizer_position, user: parent_manager, event: parent, role: :manager)
      create_session(manager, verified: true)

      get(:edit, params: { id: event.slug, tab: "reimbursements" })

      checkbox = Nokogiri::HTML5(response.body).at_css("input[name='event[reimbursements_require_organizer_peer_review]']")
      expect(checkbox).to be_present
    end

    it "lets an admin inspect the organization's associated records from the admin tab" do
      event = create(:event, plan_type: Event::Plan::Standard)
      create(:card_grant_setting, event:)
      # Unrelated to the inspectors, and would otherwise reach out to Airtable.
      allow_any_instance_of(Event).to receive(:airtable_record).and_return(nil)
      create_session(create(:user, :make_admin), verified: true)

      get(:edit, params: { id: event.slug, tab: "admin" })

      inspected = Nokogiri::HTML5(response.body).css("details > summary").filter_map { |summary| summary.text[/Inspect "(.+)" record/, 1] }
      expect(inspected.first).to eq("event")
      expect(inspected).to include("event/configuration", "event/plan/standard", "ledger", "card_grant_setting")
      expect(inspected).not_to include("nil_class")
    end

    it "sends a non-auditor who asks for the admin tab to the details tab" do
      event = create(:event)
      sign_in_organizer_of(event)

      get(:edit, params: { id: event.slug, tab: "admin" })

      expect(response).to redirect_to(edit_event_path(event.slug, tab: "details"))
    end

    it "sends an organization that can't take donations yet from the donations tab to the details tab" do
      event = create(:event, aasm_state: "pending")
      sign_in_organizer_of(event)

      get(:edit, params: { id: event.slug, tab: "donations" })

      expect(response).to redirect_to(edit_event_path(event.slug, tab: "details"))
    end

    describe "heading ids" do
      # Returns each repeated id and its count, so a failure names the id.
      def repeated_heading_ids(event, tab)
        get(:edit, params: { id: event.slug, tab: })
        # A redirect to another tab would pass without checking this one.
        expect(response).to have_http_status(:ok)
        Nokogiri::HTML5(response.body).css("h3[id]").map { it["id"] }.tally.select { _2 > 1 }
      end

      it "doesn't repeat one on the organization tab" do
        event = create(:event)
        sign_in_organizer_of(event)

        expect(repeated_heading_ids(event, "details")).to be_empty
      end

      it "doesn't repeat one on the tags tab" do
        event = create(:event)
        # The tag list's heading only renders once there's a tag.
        event.tags.create!(label: "Snacks", color: "muted", emoji: "🍕")
        sign_in_organizer_of(event)

        expect(repeated_heading_ids(event, "tags")).to be_empty
      end

      it "doesn't repeat one on the card grants tab" do
        # Standard plans don't get card grants.
        event = create(:event, plan_type: Event::Plan::HackClubAffiliate)
        # The grant settings form only renders once there's a setting.
        create(:card_grant_setting, event:)
        sign_in_organizer_of(event)

        expect(repeated_heading_ids(event, "card_grants")).to be_empty
      end

      it "doesn't repeat one on the admin tab" do
        event = create(:event)
        allow_any_instance_of(Event).to receive(:airtable_record).and_return(nil)
        create_session(create(:user, :make_admin), verified: true)

        expect(repeated_heading_ids(event, "admin")).to be_empty
      end
    end
  end

  describe "#update" do
    render_views

    let_it_be(:event) { create(:event, aasm_state: "approved", donation_thank_you_message: "Thank you!") }

    before { sign_in_organizer_of(event) }

    it "keeps donation settings and the submitted message visible with an actionable length error" do
      message = "a" * 501

      patch(:update, params: { id: event.slug, event: { tab: "donations", donation_thank_you_message: message } })

      expect(response).to have_http_status(:unprocessable_content)
      page = Nokogiri::HTML5(response.body)
      settings = page.at_css("#donations_settings")
      expect(settings).to be_present
      expect(settings.at_css(".error-card").text).to include("Donation thank you message is too long (maximum is 500 characters)")
      expect(settings.at_css("textarea[name='event[donation_thank_you_message]']").text).to eq(message)
      expect(event.reload.donation_thank_you_message).to eq("Thank you!")
    end

    it "doesn't make the browser reload a refused donation settings form, which would throw away what was typed" do
      get(:edit, params: { id: event.slug, tab: "donations" })
      expect(Nokogiri::HTML5(response.body).at_css("meta[name='turbo-visit-control'][content='reload']")).to be_present

      patch(:update, params: { id: event.slug, event: { tab: "donations", donation_page_message: "Please give!", donation_thank_you_message: "a" * 501 } })

      expect(response).to have_http_status(:unprocessable_content)
      page = Nokogiri::HTML5(response.body)
      expect(page.at_css("meta[name='turbo-visit-control']")).to be_nil
      expect(page.at_css("textarea[name='event[donation_page_message]']").text).to eq("Please give!")
    end

    it "keeps a refused card grant settings form open with the reason and what was typed" do
      event.plan.update!(type: Event::Plan::HackClubAffiliate.name)
      setting = create(:card_grant_setting, event:)

      patch(:update, params: { id: event.slug, event: { tab: "card_grants", card_grant_setting_attributes: { support_url: "orpheus@hackclub.com", support_message: "Email us!" } } })

      expect(response).to have_http_status(:unprocessable_content)
      page = Nokogiri::HTML5(response.body)
      expect(page.at_css(".error-card").text).to include("support url must start with https://, http://, or mailto:")
      expect(page.at_css("input[name='event[card_grant_setting_attributes][support_url]']")["value"]).to eq("orpheus@hackclub.com")
      expect(page.at_css("textarea[name='event[card_grant_setting_attributes][support_message]']").text).to eq("Email us!")
      expect(page.at_css("input[name='event[tab]'][value='card_grants']")).to be_present
      expect(setting.reload).to have_attributes(support_url: nil, support_message: nil)
    end

    it "explains why an approved merchant names pattern was refused" do
      event.plan.update!(type: Event::Plan::HackClubAffiliate.name)
      setting = create(:card_grant_setting, event:)

      patch(:update, params: { id: event.slug, event: { tab: "card_grants", card_grant_setting_attributes: { keyword_lock: "HCB[" } } })

      expect(response).to have_http_status(:unprocessable_content)
      page = Nokogiri::HTML5(response.body)
      expect(page.at_css(".error-card").text).to include("keyword lock must be a valid regular expression")
      expect(page.at_css("input[name='event[card_grant_setting_attributes][keyword_lock]']")["value"]).to eq("HCB[")
      expect(setting.reload.keyword_lock).to be_nil
    end

    it "saves where the donation page header image sits" do
      patch(:update, params: { id: event.slug, autosave: "true", event: { donation_header_image_focal_x: "12.5", donation_header_image_focal_y: "80", donation_header_image_zoom: "2.25" } })

      expect(response).to have_http_status(:no_content)
      expect(event.reload).to have_attributes(donation_header_image_focal_x: 12.5, donation_header_image_focal_y: 80.0, donation_header_image_zoom: 2.25)
      expect(flash[:success]).to be_nil
    end

    it "refuses a header image position outside the image" do
      patch(:update, params: { id: event.slug, autosave: "true", event: { donation_header_image_focal_x: "101", donation_header_image_zoom: "0.5" } })

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body["errors"]).to be_present
      expect(event.reload).to have_attributes(donation_header_image_focal_x: 50.0, donation_header_image_zoom: 1.0)
    end
  end

  describe "#update" do
    it "does not let an admin switch an organization into demo mode" do
      admin = create(:user, :make_admin)
      event = create(:event, name: "Existing organization")
      create_session(admin, verified: true)

      patch(:update, params: { id: event.slug, event: { demo_mode: true, short_name: "Updated" } })

      expect(response).to redirect_to(edit_event_path(event))
      expect(event.reload).to have_attributes(demo_mode: false, short_name: "Updated")
    end

    it "lets an admin set the sub-organization name prefix" do
      admin = create(:user, :make_admin)
      event = create(:event)
      create_session(admin, verified: true)

      patch(:update, params: {
              id: event.slug,
              event: { config_attributes: { id: event.config.id, subevent_name_prefix: "Athena Award — " } }
            })

      expect(event.config.reload.subevent_name_prefix).to eq("Athena Award — ")
    end

    it "opts managers out of reimbursement reviews when switched off and keeps new managers opted in" do
      manager = create(:user)
      other_manager = create(:user)
      member = create(:user)
      parent_manager = create(:user)
      parent = create(:event)
      event = create(:event, parent:)
      manager_position = create(:organizer_position, user: manager, event:, role: :manager)
      other_manager_position = create(:organizer_position, user: other_manager, event:, role: :manager)
      member_position = create(:organizer_position, user: member, event:, role: :member)
      parent_position = create(:organizer_position, user: parent_manager, event: parent, role: :manager)
      create_session(manager, verified: true)

      # Members never review
      patch(:update, params: { id: event.slug, event: { reimbursement_reviewer_position_ids: ["", other_manager_position.id, member_position.id, parent_position.id] } })

      expect(event.reload.reimbursement_reviewers).to contain_exactly(other_manager, parent_manager)

      patch(:update, params: { id: event.slug, event: { reimbursement_reviewer_position_ids: ["", other_manager_position.id] } })

      expect(event.reload.reimbursement_reviewers).to contain_exactly(other_manager)

      patch(:update, params: { id: event.slug, event: { reimbursement_reviewer_position_ids: [""] } })

      expect(response).to have_http_status(:unprocessable_content)
      expect(controller.instance_variable_get(:@event).errors.full_messages).to eq(["Select at least one reviewer"])
      expect(event.reload.reimbursement_reviewers).to contain_exactly(other_manager)

      new_manager = create(:user)
      create(:organizer_position, user: new_manager, event:, role: :manager)

      expect(event.reimbursement_reviewers).to contain_exactly(other_manager, new_manager)
      expect(manager_position.reimbursement_reviewer_opt_ins.reload).to be_empty
    end

    it "rolls back reimbursement reviewer toggles when the rest of the form doesn't save" do
      manager = create(:user)
      other_manager = create(:user)
      event = create(:event)
      manager_position = create(:organizer_position, user: manager, event:, role: :manager)
      create(:organizer_position, user: other_manager, event:, role: :manager)
      create_session(manager, verified: true)

      patch(:update, params: { id: event.slug, event: { slug: "12345", reimbursement_reviewer_position_ids: ["", manager_position.id] } })

      expect(response).to have_http_status(:unprocessable_content)
      expect(event.reload.reimbursement_reviewers).to contain_exactly(manager, other_manager)
    end

    it "lets a parent organization manager opt in to reviewing a sub-organization's reimbursements" do
      parent = create(:event)
      event = create(:event, parent:)
      manager_position = create(:organizer_position, event:, role: :manager)
      parent_position = create(:organizer_position, event: parent, role: :manager)
      create_session(parent_position.user, verified: true)

      patch(:update, params: { id: event.slug, event: { reimbursement_reviewer_position_ids: ["", manager_position.id, parent_position.id] } })

      expect(event.reload.reimbursement_reviewers).to contain_exactly(manager_position.user, parent_position.user)
      expect(parent.reimbursement_reviewers).to contain_exactly(parent_position.user)

      patch(:update, params: { id: event.slug, event: { reimbursement_reviewer_position_ids: ["", manager_position.id] } })

      expect(event.reload.reimbursement_reviewers).to contain_exactly(manager_position.user)
      expect(parent.reimbursement_reviewers).to contain_exactly(parent_position.user)
    end

    it "lets an organizer set where donors go after donating" do
      event = create(:event, aasm_state: "approved")
      sign_in_organizer_of(event)

      patch(:update, params: { id: event.slug, event: { tab: "donations", config_attributes: { id: event.config.id, donation_redirect_url: "https://example.com/thanks" } } })

      expect(response).to have_http_status(:found)
      expect(event.config.reload.donation_redirect_url).to eq("https://example.com/thanks")
    end

    context "with the donation redirect setting" do
      render_views

      let_it_be(:event) { create(:event, aasm_state: "approved") }

      before { sign_in_organizer_of(event) }

      def donation_settings
        get(:edit, params: { id: event.slug, tab: "donations" })
        Nokogiri::HTML5(response.body)
      end

      it "explains the setting in plain words and points to the help article for the rest" do
        field = donation_settings.at_css("input[name='event[config_attributes][donation_redirect_url]']")

        expect(field).to be_present
        expect(field.parent.text).to include("Learn more here")
        expect(field.parent.text).not_to include("token")
        expect(field.parent.at_css("a")["href"]).to eq("https://help.hcb.hackclub.com/en/articles/19011795-can-i-send-donors-to-my-own-website-after-they-donate")
      end

      it "isn't offered while there's no signing key, since it couldn't do anything" do
        allow(Donation::RedirectToken).to receive(:configured?).and_return(false)

        expect(donation_settings.at_css("input[name='event[config_attributes][donation_redirect_url]']")).to be_nil
      end

      it "names the field in its error" do
        patch(:update, params: { id: event.slug, event: { tab: "donations", config_attributes: { id: event.config.id, donation_redirect_url: "http://example.com" } } })

        expect(response).to have_http_status(:unprocessable_content)
        expect(Nokogiri::HTML5(response.body).at_css(".error-card").text).to include("Donation redirect URL must be a link that starts with https://")
      end
    end

    context "when the update is invalid" do
      render_views

      let(:event) { create(:event, aasm_state: "approved", donation_thank_you_message: "Thank you!") }
      let(:too_long_message) { "a" * 501 }

      before { sign_in_organizer_of(event) }

      def submit(tab:)
        patch(:update, params: { id: event.slug, event: { tab:, donation_thank_you_message: too_long_message }.compact })
        Nokogiri::HTML5(response.body)
      end

      it "keeps donation settings and the submitted message visible with an actionable length error" do
        page = submit(tab: "donations")

        expect(response).to have_http_status(:unprocessable_content)
        settings = page.at_css("#donations_settings")
        expect(settings).to be_present
        expect(settings.at_css(".error-card").text).to include("Donation thank you message is too long (maximum is 500 characters)")
        expect(settings.at_css("textarea[name='event[donation_thank_you_message]']").text).to eq(too_long_message)
        expect(event.reload.donation_thank_you_message).to eq("Thank you!")
      end

      it "doesn't ask the browser to reload the page, which would discard the errors" do
        page = submit(tab: "donations")

        expect(page.at_css("meta[name='turbo-visit-control']")).to be_nil
      end

      it "falls back to the details tab when the tab is missing or isn't a settings tab" do
        [nil, "bogus", { "x" => "1" }].each do |tab|
          page = submit(tab:)

          expect(response).to have_http_status(:unprocessable_content)
          expect(page.css("h1").map { |h1| h1.text.strip }).to include("Organization")
          expect(page.at_css("#donations_settings")).to be_nil
          expect(page.at_css(".error-card").text).to include("Donation thank you message is too long")
        end
      end

      it "doesn't show a non-auditor the admin tab" do
        page = submit(tab: "admin")

        expect(response).to have_http_status(:unprocessable_content)
        headings = page.css("h1").map { |h1| h1.text.strip }
        expect(headings).to include("Organization")
        expect(headings).not_to include("Admin")
        expect(response.body).not_to include("slug history")
      end

      context "and the organization can't use the submitted tab" do
        let(:event) { create(:event, aasm_state: "pending", donation_thank_you_message: "Thank you!") }

        it "falls back to the details tab" do
          page = submit(tab: "donations")

          expect(response).to have_http_status(:unprocessable_content)
          headings = page.css("h1").map { |h1| h1.text.strip }
          expect(headings).to include("Organization")
          expect(headings).not_to include("Donations")
          expect(page.at_css(".error-card").text).to include("Donation thank you message is too long")
        end
      end
    end
  end

  describe "#reimbursements" do
    render_views

    it "only asks for a reviewer if the organization lets submitters pick one" do
      manager = create(:user)
      event = create(:event)
      create(:organizer_position, user: manager, event:, role: :manager)
      create_session(manager, verified: true)

      get(:reimbursements, params: { event_id: event.slug })

      expect(response.body).not_to include("reimbursement_report_reviewer_wrapper")

      event.update!(reimbursement_reviewer_selection: :optional)
      get(:reimbursements, params: { event_id: event.slug })

      select = Nokogiri::HTML5(response.body).at_css("#reimbursement_report_reviewer_wrapper select")
      expect(select).to be_present
      expect(select["disabled"]).to be_nil
      expect(select.at_css("option[selected]")).to be_nil
      expect(select["data-invite-default"]).to eq(manager.public_id)
    end

    it "shows each report's own amount on every page when reports share a created_at" do
      event = create(:event)
      sign_in_organizer_of(event)

      created_at = 1.day.ago
      amounts = (1..40).to_h do |i|
        report = create(:reimbursement_report, event:, user: create(:user))
        report.update_columns(created_at:)
        create(:reimbursement_expense, report:).update_columns(amount_cents: i * 100)
        [reimbursement_report_path(report), Money.from_cents(i * 100, "USD").format]
      end

      (1..8).each do |page|
        get(:reimbursements, params: { event_id: event.slug, per: 5, page: })

        expect(response).to have_http_status(:ok)
        rows = Nokogiri::HTML5(response.body).css("table tbody tr")
        expect(rows.size).to eq(5)
        rows.each do |row|
          expect(row.css("td.text-right").first.text.strip).to eq(amounts.fetch(row.at_css("a.stretched-link")["href"]))
        end
      end
    end
  end

  describe "#payments" do
    render_views

    it "lists outgoing disbursements as Disbursement::Outgoing and renders the recipient org" do
      organizer = create(:user)
      event = create(:event)
      create(:organizer_position, user: organizer, event:)
      Flipper.enable(:payments_contractors_refresh_2026_06_26, event)

      recipient = create(:event, name: "Receiving Organization")
      create(:disbursement, source_event: event, event: recipient)

      create_session(organizer, verified: true)

      get(:payments, params: { event_id: event.slug })

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Receiving Organization")
    end

    context "when searching recipients" do
      let_it_be(:event) { create(:event, :with_positive_balance, plan_type: Event::Plan::Standard, is_public: true) }

      before do
        Flipper.enable(:payments_contractors_refresh_2026_06_26, event)
        stub_column_institution_lookup
        create(:wire, event:, recipient_name: "Wanda Wire", recipient_email: "wanda.wire@example.com")
        create_paypal_transfer(event, "Paula Paypal", "paula.paypal@example.com")
        create_wise_transfer(event, "Wilma Wise", "wilma.wise@example.com")
        create(:payment, payee: create(:payee, event:, display_name: "Penny Payment", email: "penny.payment@example.com"))
      end

      include_examples "a recipient search that only matches emails for organizers", :payments, {
        "wire"            => ["Wanda Wire", "wanda.wire@example.com"],
        "PayPal transfer" => ["Paula Paypal", "paula.paypal@example.com"],
        "Wise transfer"   => ["Wilma Wise", "wilma.wise@example.com"],
        "payment"         => ["Penny Payment", "penny.payment@example.com"],
      }
    end
  end

  describe "#donation_overview" do
    render_views
    include DonationSupport

    def donation_rows(body)
      Nokogiri::HTML5(body).css("article.table-container tbody tr")
    end

    # A paid donation always has a pending transaction, and so a ledger item for
    # the overview to link to: StripeController imports one in the same webhook
    # that moves the donation out of pending. The factory skips that, so mirror it.
    def create_deposited_donation(**attrs)
      donation = create(:donation, event:, aasm_state: "deposited", **attrs)
      rpdt = create(:raw_pending_donation_transaction, donation_transaction_id: donation.id.to_s, amount_cents: donation.amount, date_posted: Date.current)
      create(:canonical_pending_transaction, raw_pending_donation_transaction: rpdt, amount_cents: donation.amount, event:)
      donation
    end

    before { stub_donation_payment_intent_creation }

    let_it_be(:event) { create(:event, is_public: true) }
    let!(:anonymous_donation) { create_deposited_donation(name: "Jane Appleseed", email: "jane.appleseed@example.com", anonymous: true) }
    let!(:public_donation) { create_deposited_donation(name: "Jane Jones", email: "jane.jones@example.com", anonymous: false) }

    context "as a signed out visitor" do
      it "lists anonymous donors when there is no search" do
        get(:donation_overview, params: { event_id: event.slug })

        expect(response).to have_http_status(:ok)
        rows = donation_rows(response.body)
        expect(rows.size).to eq(2)
        expect(rows.map(&:text)).to include(a_string_including("Anonymous"), a_string_including("Jane Jones"))
        expect(response.body).not_to include("Jane Appleseed")
      end

      it "does not match anonymous donors by name" do
        get(:donation_overview, params: { event_id: event.slug, q: "Appleseed" })

        expect(response).to have_http_status(:ok)
        expect(donation_rows(response.body)).to be_empty
      end

      it "does not match anonymous donors by email" do
        get(:donation_overview, params: { event_id: event.slug, q: "jane.appleseed@example.com" })

        expect(response).to have_http_status(:ok)
        expect(donation_rows(response.body)).to be_empty
      end

      it "still matches donors who are not anonymous" do
        get(:donation_overview, params: { event_id: event.slug, q: "Jane" })

        expect(response).to have_http_status(:ok)
        rows = donation_rows(response.body)
        expect(rows.size).to eq(1)
        expect(rows.first.text).to include("Jane Jones")
        expect(rows.first.text).not_to include("Anonymous")
      end

      it "does not match donors who are not anonymous by email" do
        get(:donation_overview, params: { event_id: event.slug, q: "jane.jones@example.com" })

        expect(response).to have_http_status(:ok)
        expect(donation_rows(response.body)).to be_empty
      end

      it "does not match donors who are not anonymous by an email prefix" do
        get(:donation_overview, params: { event_id: event.slug, q: "jane.jo" })

        expect(response).to have_http_status(:ok)
        expect(donation_rows(response.body)).to be_empty
      end
    end

    context "as an organizer" do
      before { sign_in_organizer_of(event) }

      it "matches anonymous donors by name" do
        get(:donation_overview, params: { event_id: event.slug, q: "Appleseed" })

        expect(response).to have_http_status(:ok)
        rows = donation_rows(response.body)
        expect(rows.size).to eq(1)
        expect(rows.first.text).to include("Jane Appleseed")
      end

      it "links a donation with no ledger item to its HCB code" do
        donation = create(:donation, event:, aasm_state: "deposited", name: "Leo Ledgerless")
        expect(donation.ledger_item).to be_nil

        get(:donation_overview, params: { event_id: event.slug })

        expect(response).to have_http_status(:ok)
        row = donation_rows(response.body).find { |r| r.text.include?("Leo Ledgerless") }
        expect(row.at_css("a.stretched-link")["href"]).to eq(hcb_code_path(donation.local_hcb_code))
      end

      it "matches anonymous donors by email" do
        get(:donation_overview, params: { event_id: event.slug, q: "jane.appleseed@example.com" })

        expect(response).to have_http_status(:ok)
        rows = donation_rows(response.body)
        expect(rows.size).to eq(1)
        expect(rows.first.text).to include("Jane Appleseed")
      end

      it "matches donors who are not anonymous by email" do
        get(:donation_overview, params: { event_id: event.slug, q: "jane.jones@example.com" })

        expect(response).to have_http_status(:ok)
        rows = donation_rows(response.body)
        expect(rows.size).to eq(1)
        expect(rows.first.text).to include("Jane Jones")
      end
    end
  end

  describe "#contractors" do
    render_views

    let_it_be(:event) { create(:event, plan_type: Event::Plan::Standard, is_public: true) }

    before do
      Flipper.enable(:payments_contractors_refresh_2026_06_26, event)
      create(:payroll_position, payee: create(:payee, event:, display_name: "Casey Contractor", email: "casey.contractor@example.com"))
    end

    context "as a signed out visitor" do
      it "matches contractors by name" do
        get(:contractors, params: { event_id: event.slug, q: "Casey" })

        expect(response).to have_http_status(:ok)
        rows = table_container_rows(response.body)
        expect(rows.size).to eq(1)
        expect(rows.first.text).to include("Casey Contractor")
        expect(response.body).not_to include("casey.contractor@example.com")
      end

      it "does not match contractors by email" do
        get(:contractors, params: { event_id: event.slug, q: "casey.contractor@example.com" })

        expect(response).to have_http_status(:ok)
        expect(table_container_rows(response.body)).to be_empty
      end

      # The scope matches prefixes, so without this the email could be
      # enumerated a few characters at a time.
      it "does not match contractors by an email prefix" do
        get(:contractors, params: { event_id: event.slug, q: "casey.con" })

        expect(response).to have_http_status(:ok)
        expect(table_container_rows(response.body)).to be_empty
      end
    end

    context "as an organizer" do
      before { sign_in_organizer_of(event) }

      it "matches contractors by email" do
        get(:contractors, params: { event_id: event.slug, q: "casey.contractor@example.com" })

        expect(response).to have_http_status(:ok)
        rows = table_container_rows(response.body)
        expect(rows.size).to eq(1)
        expect(rows.first.text).to include("Casey Contractor")
      end

      it "sorts contractors by the requested column" do
        create(:payroll_position, payee: create(:payee, event:, display_name: "Avery Contractor", email: "avery@example.com"))

        get(:contractors, params: { event_id: event.slug, sort: "name", direction: "asc" })
        names = table_container_rows(response.body).map(&:text)
        expect(names.index { |t| t.include?("Avery") }).to be < names.index { |t| t.include?("Casey") }

        get(:contractors, params: { event_id: event.slug, sort: "name", direction: "desc" })
        names = table_container_rows(response.body).map(&:text)
        expect(names.index { |t| t.include?("Casey") }).to be < names.index { |t| t.include?("Avery") }
      end
    end
  end

  describe "#card_overview" do
    render_views

    let_it_be(:event) { create(:event) }
    let_it_be(:organizer) { create(:user, full_name: "Zed Organizer") }

    def create_card(user, **attrs)
      cardholder = user.stripe_cardholder || create(:stripe_cardholder, user:)
      create(:stripe_card, :with_stripe_id, event:, stripe_cardholder: cardholder, **attrs)
    end

    def page_for(**params)
      get(:card_overview, params: { event_id: event.slug, **params })
      Nokogiri::HTML5(response.body)
    end

    before do
      create(:organizer_position, user: organizer, event:)
      create_session(organizer, verified: true)
    end

    it "lets organizers search by the last four digits" do
      create_card(organizer, name: "Organizer Card")

      expect(page_for(q: "9876").text).to include("Organizer Card")
    end

    it "keeps the filter menu beside the search when a filter is applied" do
      page = page_for(status: "active")

      expect(page.css("form + [data-controller='menu']")).to be_present
    end

    it "renders the cards directly on the page" do
      create_card(organizer, name: "Organizer Card")

      page = page_for(status: "active")

      expect(page.text).to include("Organizer Card")
      expect(page.at_css("turbo-frame#stripe_cards")).to be_nil
    end

    it "treats LIKE wildcards in the search literally" do
      create_card(organizer, name: "snake_case")
      create_card(organizer, name: "snakeXcase")

      page = page_for(q: "_")

      expect(page.text).to include("snake_case")
      expect(page.text).not_to include("snakeXcase")
    end

    it "shows no cards for an unknown cardholder instead of all of them" do
      create_card(organizer, name: "Organizer Card")

      page = page_for(user: "not-a-real-person")

      expect(page.text).not_to include("Organizer Card")
      expect(page.text).to include("doesn’t have any")
    end

    it "still filters by a cardholder who has left the team" do
      former_member = create(:user, full_name: "Former Member")
      create_card(former_member, name: "Former Member Card")
      create_card(organizer, name: "Organizer Card")

      page = page_for(user: former_member.public_id)

      expect(page.text).to include("Former Member Card")
      expect(page.text).not_to include("Organizer Card")
    end

    it "counts only active cards in each cardholder's badge" do
      create_card(organizer)
      2.times { create_card(organizer, stripe_status: "canceled") }

      expect(page_for.at_css("section .mention + .badge").text).to eq("1")
    end

    it "groups cards by user with the viewer first and previews three per user", :aggregate_failures do
      other = create(:user, full_name: "Aaron Aardvark")
      create_card(other)
      4.times { create_card(organizer) }

      page = page_for

      sections = page.css("section .mention")
      expect(sections.map { |s| s.text.squish }).to eq([organizer.initial_name, other.initial_name])
      expect(page.css(".mixed-grid").first.css(".stripe-card").count).to eq(3)
      expect(page.text).to include("+1 more")
    end

    it "orders the other cardholders by how many active cards they have" do
      fewer_active = create(:user, full_name: "Aaron Aardvark")
      create_card(fewer_active)
      3.times { create_card(fewer_active, stripe_status: "canceled") }
      more_active = create(:user, full_name: "Mallory Mole")
      2.times { create_card(more_active) }
      create_card(organizer)

      sections = page_for.css("section .mention")

      expect(sections.map { |s| s.text.squish }).to eq([organizer.initial_name, more_active.initial_name, fewer_active.initial_name])
    end

    it "drops the page number when toggling between grid and list" do
      toggle = page_for(page: 2, status: "active").at_css("a.pop[href*='view=list']")

      expect(toggle["href"]).to include("status=active")
      expect(toggle["href"]).not_to include("page=")
    end
  end

  describe "#card_overview for auditors" do
    render_views

    it "shows them the last four digits and card links in the list view", :aggregate_failures do
      event = create(:event)
      card = create(:stripe_card, :with_stripe_id, event:, stripe_cardholder: create(:stripe_cardholder), initially_activated: true, last4: "4242")
      create_session(create(:user, :make_auditor), verified: true)

      get(:card_overview, params: { event_id: event.slug, view: "list" })
      page = Nokogiri::HTML5(response.body)

      expect(page.text).to include("•••• •••• •••• 4242")
      expect(page.css("a[href='#{stripe_card_path(card)}']")).to be_present
    end
  end

  describe "#card_overview for viewers without access to cards" do
    render_views

    let(:event) { create(:event, is_public: true) }
    # The slug is built at sign up, before the preferred name is set
    # slug: nil lets the model build the slug from the legal name, as it does for real users.
    let_it_be(:cardholder) { create(:user, full_name: "Legal Name", slug: nil).tap { |user| user.update!(preferred_name: "Chosen Name") } }
    let!(:stripe_card) do
      create(:stripe_card, :with_stripe_id, event:, stripe_cardholder: create(:stripe_cardholder, user: cardholder), name: "Snacks")
    end

    def page_for(**params)
      get(:card_overview, params: { event_id: event.slug, **params })
      Nokogiri::HTML5(response.body)
    end

    it "doesn't let the public find cards by their hidden last four digits" do
      expect(page_for(q: stripe_card.last4).text).not_to include("Snacks")
    end

    it "doesn't reveal a cardholder's legal name, even through their slug", :aggregate_failures do
      page_for

      expect(cardholder.slug).to eq("legal-name")
      expect(response.body).not_to include("Legal Name")
      expect(response.body).not_to include(cardholder.slug)
    end

    it "doesn't find cardholders by slug" do
      expect(page_for(user: cardholder.slug).text).not_to include("Snacks")
    end

    context "when signed in without a role on the organization" do
      before { create_session(create(:user), verified: true) }

      it "doesn't wrap cards in a link", :aggregate_failures do
        cards = page_for.css(".stripe-card")

        expect(cards).to be_present
        expect(cards.flat_map { |card| card.ancestors("a").to_a }).to be_empty
      end

      it "doesn't make list rows clickable", :aggregate_failures do
        page = page_for(view: "list")

        expect(page.text).to include("Chosen Name")
        expect(page.css("tr.clickable, a[href='#{stripe_card_path(stripe_card)}']")).to be_empty
      end
    end

    context "on a private organization" do
      let(:event) { create(:event, is_public: false) }

      before { create_session(create(:user), verified: true) }

      it "turns outsiders away before touching their view preference", :aggregate_failures do
        page_for(view: "list", q: stripe_card.last4)

        expect(response).to redirect_to(root_path)
        expect(response.cookies).not_to have_key("card_overview_view")
      end
    end
  end

  describe "#sub_organizations" do
    render_views

    let_it_be(:parent) { create(:event, is_public: true, name: "Parent Organization") }
    let!(:transparent_sub) do
      create(:event, parent:, is_public: true, name: "Transparent Sub-organization", slug: "transparent-sub-organization")
    end
    let!(:private_sub) do
      create(:event, parent:, is_public: false, name: "Private Sub-organization", slug: "private-sub-organization")
    end

    context "as a signed out visitor" do
      it "lists only transparent sub-organizations, with a balance frame for only those", :aggregate_failures do
        get(:sub_organizations, params: { event_id: parent.slug })

        document = Nokogiri::HTML5(response.body)

        expect(response.body).to include("Transparent Sub-organization")
        expect(response.body).not_to include("Private Sub-organization")
        expect(document.at_css("##{dom_id_for_balance(transparent_sub)}")).to be_present
        expect(document.at_css("##{dom_id_for_balance(private_sub)}")).to be_nil
      end

      it "excludes private sub-organizations from the CSV export", :aggregate_failures do
        get(:sub_organizations, params: { event_id: parent.slug }, format: :csv)

        expect(response.body).to include("Transparent Sub-organization")
        expect(response.body).not_to include("Private Sub-organization")
      end

      it "exports the whole subtree with each row's parent, so the tree can be rebuilt", :aggregate_failures do
        grandchild = create(:event, parent: transparent_sub, is_public: true, name: "Transparent Grandchild")

        get(:sub_organizations, params: { event_id: parent.slug }, format: :csv)

        rows = CSV.parse(response.body, headers: true).index_by { |row| row["Name"] }
        expect(rows.keys).to match_array(["Transparent Sub-organization", "Transparent Grandchild"])
        expect(rows["Transparent Sub-organization"]["Parent ID"]).to eq(parent.public_id)
        expect(rows["Transparent Grandchild"]["ID"]).to eq(grandchild.public_id)
        expect(rows["Transparent Grandchild"]["Parent ID"]).to eq(transparent_sub.public_id)
      end

      it "excludes private sub-organizations from the XLSX export", :aggregate_failures do
        get(:sub_organizations, params: { event_id: parent.slug }, format: :xlsx)

        strings = xlsx_strings(response.body)
        expect(strings).to include("Transparent Sub-organization")
        expect(strings).not_to include("Private Sub-organization")
      end
    end

    context "with a hidden sub-organization" do
      let!(:hidden_sub) do
        create(:event, parent:, is_public: true, name: "Hidden Sub-organization", hidden_at: Time.current)
      end

      it "hides it from a signed out visitor" do
        get(:sub_organizations, params: { event_id: parent.slug })

        expect(response.body).not_to include("Hidden Sub-organization")
      end

      context "as an organizer" do
        before { sign_in_organizer_of(parent) }

        it "sets it aside in a collapsed section rather than the main list", :aggregate_failures do
          get(:sub_organizations, params: { event_id: parent.slug, view: "grid" })

          document = Nokogiri::HTML5(response.body)
          hidden_section = document.at_css("details#hidden_sub_organizations")
          main_list = document.at_css("ul#sub_organizations")

          expect(hidden_section.text).to include("Hidden Sub-organization")
          expect(main_list.text).not_to include("Hidden Sub-organization")
          expect(main_list.text).to include("Transparent Sub-organization")
        end

        # The tree keeps them in place rather than in their own section.
        it "lists it inline in the table view, badged as hidden", :aggregate_failures do
          get(:sub_organizations, params: { event_id: parent.slug, view: "list" })

          row = Nokogiri::HTML5(response.body).at_css("tr#sub_organization_row_#{hidden_sub.public_id}")

          expect(table_row_names(response.body)).to include("Hidden Sub-organization")
          expect(row.css(".badge").map { |badge| badge.text.strip }).to include("Hidden")
        end
      end
    end

    context "as an organizer of the parent organization" do
      it "lists every sub-organization", :aggregate_failures do
        sign_in_organizer_of(parent)

        get(:sub_organizations, params: { event_id: parent.slug })

        expect(response.body).to include("Transparent Sub-organization")
        expect(response.body).to include("Private Sub-organization")
      end

      it "keeps every tag on a card when filtering the grid by one tag", :aggregate_failures do
        alpha = Event::ScopedTag.create!(name: "alpha", parent_event: parent)
        beta = Event::ScopedTag.create!(name: "beta", parent_event: parent)
        transparent_sub.scoped_tags << [alpha, beta]
        sign_in_organizer_of(parent)

        get(:sub_organizations, params: { event_id: parent.slug, view: "grid", tag: "alpha" })

        main_list = Nokogiri::HTML5(response.body).at_css("ul#sub_organizations")
        tags = main_list.css(".event_#{transparent_sub.id}_scoped_tags [data-scoped-tag]").map { |badge| badge.text.strip }
        expect(main_list.text).not_to include("Private Sub-organization")
        expect(tags).to match_array(%w[alpha beta])
      end

      # Tag names are only unique within a parent organization. The other
      # organization's tag is created first, so an unscoped lookup would find it.
      it "filters the grid by this organization's tag, not another organization's with the same name" do
        Event::ScopedTag.create!(name: "alpha", parent_event: create(:event))
        transparent_sub.scoped_tags << Event::ScopedTag.create!(name: "alpha", parent_event: parent)
        sign_in_organizer_of(parent)

        get(:sub_organizations, params: { event_id: parent.slug, view: "grid", tag: "alpha" })

        titles = Nokogiri::HTML5(response.body).css("ul#sub_organizations [id$='-title']").map { |title| title.text.strip }
        expect(titles).to eq(["Transparent Sub-organization"])
      end

      it "deletes a tag from a card through the parent organization, which owns it" do
        tag = Event::ScopedTag.create!(name: "alpha", parent_event: parent)
        sign_in_organizer_of(parent)

        get(:sub_organizations, params: { event_id: parent.slug, view: "grid" })

        forms = Nokogiri::HTML5(response.body).css("ul#sub_organizations form:has(button[title='Delete this tag'])")
        expect(forms.map { |form| form["action"] }.uniq).to eq([event_scoped_tag_path(parent, tag)])
      end

      it "renders every descendant as a collapsible tree in the XLSX export", :aggregate_failures do
        nested = create(:event, parent: transparent_sub, is_public: true, name: "Nested Sub-organization")
        sign_in_organizer_of(parent)

        get(:sub_organizations, params: { event_id: parent.slug }, format: :xlsx)

        strings = xlsx_strings(response.body)
        expect(strings).to include("Transparent Sub-organization", "Private Sub-organization")
        # Nested descendants are indented under their parent...
        expect(strings).to include("    #{nested.name}")
        # ...and grouped so Excel renders them collapsible.
        sheet = xlsx_entry(response.body, "xl/worksheets/sheet1.xml")
        expect(sheet).to include('outlineLevel="1"')
        # Descendants start hidden, and every row with children carries the
        # collapsed flag, so the tree opens fully collapsed.
        expect(sheet).to include('hidden="1"')
        expect(sheet).to include('collapsed="1"')
        # Excel hides the grouping gutter entirely when this attribute is set,
        # even though Google Sheets ignores it. See SubOrganizationsExport.
        expect(sheet).not_to include("showOutlineSymbols")
      end
    end

    describe "the count in the heading" do
      def heading_count(body)
        Nokogiri::HTML5(body).at_css("h1.heading .badge").text.strip
      end

      before { create(:event, parent: transparent_sub, is_public: true, name: "Transparent Grandchild") }

      it "counts only the immediate sub-organizations a signed out visitor can see" do
        get(:sub_organizations, params: { event_id: parent.slug })

        expect(heading_count(response.body)).to eq("1")
      end

      it "counts every immediate sub-organization for an organizer, in either view", :aggregate_failures do
        sign_in_organizer_of(parent)

        get(:sub_organizations, params: { event_id: parent.slug, view: "list" })
        expect(heading_count(response.body)).to eq("2")

        get(:sub_organizations, params: { event_id: parent.slug, view: "grid" })
        expect(heading_count(response.body)).to eq("2")
      end
    end
  end

  describe "#sub_organizations, in the table view" do
    render_views

    let_it_be(:parent) { create(:event, is_public: true, name: "Parent Organization") }
    let!(:transparent_sub) do
      create(:event, parent:, is_public: true, name: "Transparent Sub-organization", slug: "transparent-sub-organization")
    end
    let!(:private_sub) do
      create(:event, parent:, is_public: false, name: "Private Sub-organization", slug: "private-sub-organization")
    end

    it "starts collapsed at the immediate sub-organizations", :aggregate_failures do
      grandchild = create(:event, parent: transparent_sub, is_public: true, name: "Transparent Grandchild")

      get(:sub_organizations, params: { event_id: parent.slug, view: "list" })

      expect(table_row_names(response.body)).to eq(["Transparent Sub-organization"])
      expect(response.body).not_to include(grandchild.name)
    end

    it "omits private sub-organizations from a signed out visitor" do
      get(:sub_organizations, params: { event_id: parent.slug, view: "list" })

      expect(table_row_names(response.body)).to eq(["Transparent Sub-organization"])
    end

    # Event's default scope orders by id, which plain `order` would not displace.
    it "sorts the rows by name" do
      create(:event, parent:, is_public: true, name: "Anchor Sub-organization")
      create(:event, parent:, is_public: true, name: "Middle Sub-organization")

      get(:sub_organizations, params: { event_id: parent.slug, view: "list" })

      expect(table_row_names(response.body)).to eq(
        ["Anchor Sub-organization", "Middle Sub-organization", "Transparent Sub-organization"]
      )
    end

    it "lists private sub-organizations for an organizer, badged as private", :aggregate_failures do
      sign_in_organizer_of(parent)

      get(:sub_organizations, params: { event_id: parent.slug, view: "list" })

      row = Nokogiri::HTML5(response.body).at_css("tr#sub_organization_row_#{private_sub.public_id}")

      expect(table_row_names(response.body)).to match_array(["Transparent Sub-organization", "Private Sub-organization"])
      expect(row.css(".badge").map { |badge| badge.text.strip }).to include("Private")
    end

    # An unexpandable row looks like a leaf; an expander would give it away.
    it "offers no expander for a branch whose sub-organizations are all private" do
      create(:event, parent: transparent_sub, is_public: false, name: "Private Grandchild")

      get(:sub_organizations, params: { event_id: parent.slug, view: "list" })

      row = Nokogiri::HTML5(response.body).at_css("tr#sub_organization_row_#{transparent_sub.public_id}")
      expect(row.at_css("button.sub-organization-row__toggle")).to be_nil
    end

    it "offers an expander to an organizer who can see the private sub-organizations" do
      create(:event, parent: transparent_sub, is_public: false, name: "Private Grandchild")
      sign_in_organizer_of(parent)

      get(:sub_organizations, params: { event_id: parent.slug, view: "list" })

      row = Nokogiri::HTML5(response.body).at_css("tr#sub_organization_row_#{transparent_sub.public_id}")
      expect(row.at_css("button.sub-organization-row__toggle")).to be_present
    end

    # The expander has to sit outside the row-wide link, or it would navigate.
    it "links the whole row, with the expander alongside the link", :aggregate_failures do
      create(:event, parent: transparent_sub, is_public: true, name: "Transparent Grandchild")

      get(:sub_organizations, params: { event_id: parent.slug, view: "list" })

      row = Nokogiri::HTML5(response.body).at_css("tr#sub_organization_row_#{transparent_sub.public_id}")

      expect(row["class"]).to include("clickable")
      expect(row.at_css("a.stretched-link")["href"]).to eq("/#{transparent_sub.slug}")
      expect(row.at_css("button.sub-organization-row__toggle")).to be_present
      expect(row.at_css(".sub-organization-row__title").name).to eq("span")
    end

    # Inside the table, a sticky element would stick to its horizontal scroll.
    it "wires up the bar that pins the organizations you are scrolled inside of", :aggregate_failures do
      get(:sub_organizations, params: { event_id: parent.slug, view: "list" })

      document = Nokogiri::HTML5(response.body)
      controller = document.at_css("[data-controller='sub-organization-tree']")

      expect(controller.at_css("[data-sub-organization-tree-target='pinned']")).to be_present
      expect(controller.at_css("table")).to be_present
      expect(controller.at_css(".table-container [data-sub-organization-tree-target='pinned']")).to be_nil
      expect(controller["data-action"].split)
        .to include("scroll@window->sub-organization-tree#repin:passive")
    end

    it "remembers the chosen view between visits" do
      get(:sub_organizations, params: { event_id: parent.slug, view: "list" })
      get(:sub_organizations, params: { event_id: parent.slug })

      expect(response.body).to include("sub-organization-row")
    end
  end

  describe "#async_sub_organization_rows" do
    render_views

    let_it_be(:parent) { create(:event, is_public: true, name: "Parent Organization") }
    let!(:transparent_sub) do
      create(:event, parent:, is_public: true, name: "Transparent Sub-organization", slug: "transparent-sub-organization")
    end

    it "renders the rows one level under the expanded organization", :aggregate_failures do
      create(:event, parent: transparent_sub, is_public: true, name: "Transparent Grandchild")

      get(:async_sub_organization_rows, params: { event_id: transparent_sub.slug, guides: "1" })

      expect(table_row_names(response.body)).to eq(["Transparent Grandchild"])
      expect(response.body).to include('data-depth="1"')
    end

    it "omits private sub-organizations from a signed out visitor" do
      create(:event, parent: transparent_sub, is_public: true, name: "Transparent Grandchild")
      create(:event, parent: transparent_sub, is_public: false, name: "Private Grandchild")

      get(:async_sub_organization_rows, params: { event_id: transparent_sub.slug, guides: "1" })

      expect(table_row_names(response.body)).to eq(["Transparent Grandchild"])
    end

    # Get this wrong and a branch appears to continue past its last row.
    it "carries the tree's connecting lines down into the expanded level", :aggregate_failures do
      create(:event, parent: transparent_sub, is_public: true, name: "First Grandchild")
      create(:event, parent: transparent_sub, is_public: true, name: "Second Grandchild")

      get(:async_sub_organization_rows, params: { event_id: transparent_sub.slug, guides: "10" })

      rows = table_rows(response.body)

      expect(rows.map { |row| row["data-depth"] }).to eq(["2", "2"])
      # "10": one level still carrying a line, one whose branch has ended.
      expect(rows.first.css(".sub-organization-row__guide").map { |guide| guide["class"].split.last })
        .to eq(["sub-organization-row__guide--line", "sub-organization-row__guide--connector"])
      # Only the final row closes the branch off.
      expect(rows.map { |row| row["class"].include?("sub-organization-row--last") }).to eq([false, true])
    end

    it "ignores a guides value that isn't a run of flags" do
      create(:event, parent: transparent_sub, is_public: true, name: "Transparent Grandchild")

      get(:async_sub_organization_rows, params: { event_id: transparent_sub.slug, guides: "../nonsense" })

      expect(response.body).to include('data-depth="0"')
    end

    # Authorizing the organization being expanded is what stops the table from
    # being walked by hand into a branch the viewer cannot see.
    it "refuses to expand a private organization for a signed out visitor" do
      private_sub = create(:event, parent:, is_public: false, name: "Private Sub-organization")
      create(:event, parent: private_sub, is_public: true, name: "Transparent Grandchild")

      get(:async_sub_organization_rows, params: { event_id: private_sub.slug, guides: "1" })

      expect(response).to have_http_status(:redirect)
    end
  end

  describe "#team" do
    render_views

    let_it_be(:parent) { create(:event, name: "Parent Organization") }
    let_it_be(:event) { create(:event, parent:, name: "Sub Organization") }

    before { sign_in_organizer_of(event) }

    # The callout's list, as { user's displayed name => the role it credits them with }.
    def indirect_access
      get(:team, params: { event_id: event.slug })

      Nokogiri::HTML5(response.body).css("#parent_organization_access .grid > span").to_h do |row|
        [row.at_css(".mention").text.squish, row.text.include?("can manage") ? "manager" : "reader"]
      end
    end

    it "collapses the parent organization callout by default", :aggregate_failures do
      get(:team, params: { event_id: event.slug })

      callout = Nokogiri::HTML5(response.body).at_css("details#parent_organization_access")
      expect(callout.text).to include("The team behind Parent Organization also has access to Sub Organization")
      expect(callout.attributes).not_to have_key("open")
    end

    it "grants a reader on the parent read access here" do
      reader = create(:user)
      create(:organizer_position, user: reader, event: parent, role: :reader)

      expect(indirect_access).to eq({ reader.initial_name => "reader" })
    end

    # A member of the parent only inherits read access here, so their own
    # member position is the higher of the two and already appears in the
    # team list.
    it "grants a member on the parent only read access here" do
      member = create(:user)
      create(:organizer_position, user: member, event: parent, role: :member)

      expect(indirect_access).to eq({ member.initial_name => "reader" })
    end

    it "grants a manager on the parent full management here" do
      manager = create(:user)
      create(:organizer_position, user: manager, event: parent, role: :manager)

      expect(indirect_access).to eq({ manager.initial_name => "manager" })
    end

    it "takes the highest role when the user holds positions on several ancestors" do
      grandparent = create(:event)
      parent.update!(parent: grandparent)
      user = create(:user)
      create(:organizer_position, user:, event: parent, role: :reader)
      create(:organizer_position, user:, event: grandparent, role: :manager)

      expect(indirect_access).to eq({ user.initial_name => "manager" })
    end

    it "omits a user whose position here already matches what they inherit" do
      user = create(:user)
      create(:organizer_position, user:, event: parent, role: :reader)
      create(:organizer_position, user:, event:, role: :reader)

      expect(indirect_access).to eq({})
    end

    it "omits a user whose position here outranks what they inherit" do
      user = create(:user)
      create(:organizer_position, user:, event: parent, role: :member)
      create(:organizer_position, user:, event:, role: :member)

      expect(indirect_access).to eq({})
    end

    it "keeps a user whose inherited role outranks their position here" do
      user = create(:user)
      create(:organizer_position, user:, event: parent, role: :manager)
      create(:organizer_position, user:, event:, role: :member)

      expect(indirect_access).to eq({ user.initial_name => "manager" })
    end

    it "lists managers before readers" do
      reader = create(:user, full_name: "Aaron Reader")
      manager = create(:user, full_name: "Zoe Manager")
      create(:organizer_position, user: reader, event: parent, role: :reader)
      create(:organizer_position, user: manager, event: parent, role: :manager)

      expect(indirect_access.keys).to eq([manager.initial_name, reader.initial_name])
    end
  end

  describe "the two-factor requirement in #recent_activity" do
    render_views

    let(:event) { create(:event, is_public: true) }

    before do
      signee = create(:organizer_position, event:, role: :manager, is_signee: true).user
      PublicActivity.with_tracking { event.create_activity(key: "event.two_factor_authentication_required", owner: signee, event_id: event.id) }
    end

    it "is hidden from visitors to a transparent organization" do
      get(:recent_activity, params: { event_id: event.slug })

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("started requiring two-factor authentication")
    end

    it "is shown to organizers" do
      create_session(create(:organizer_position, event:).user, verified: true)

      get(:recent_activity, params: { event_id: event.slug })

      expect(response.body).to include("started requiring two-factor authentication")
    end
  end

  describe "the two-factor authentication indicator on #team" do
    render_views

    let(:event) { create(:event, is_public: true) }
    # Signed out visitors only see members who have a preferred name.
    let!(:protected_member) { create(:user, :with_two_factor_authentication, preferred_name: "Protected") }
    let!(:exposed_member) { create(:user, preferred_name: "Exposed") }

    before do
      create(:organizer_position, user: protected_member, event:, role: :member)
      create(:organizer_position, user: exposed_member, event:, role: :member)
    end

    # { user => "true"/"false" } for every card or row that carries an indicator.
    def indicators(view:)
      get(:team, params: { event_id: event.slug, view: })

      entries = Nokogiri::HTML5(response.body).css(view == "list" ? "tbody tr" : ".organizer-position")
      [protected_member, exposed_member].filter_map do |user|
        entry = entries.find { |e| e.text.include?(user.preferred_name) }
        expect(entry).to be_present
        indicator = entry.at_css("[data-two-factor-authentication]")
        [user, indicator["data-two-factor-authentication"]] if indicator
      end.to_h
    end

    %w[grid list].each do |view|
      it "shows a manager each member's status in the #{view} view" do
        manager = create(:user)
        create(:organizer_position, user: manager, event:, role: :manager)
        create_session(manager, verified: true)

        expect(indicators(view:)).to eq(protected_member => "on", exposed_member => "off")
      end

      it "marks members who are locked out in the #{view} view" do
        manager = create(:user, :with_two_factor_authentication)
        create(:organizer_position, user: manager, event:, role: :manager)
        require_two_factor_authentication!(event, at: 8.days.ago)
        create_session(manager, verified: true)

        expect(indicators(view:)).to eq(protected_member => "on", exposed_member => "locked_out")
      end

      it "hides it from a member in the #{view} view, so the roster isn't a list of accounts without it" do
        member = create(:user)
        create(:organizer_position, user: member, event:, role: :member)
        create_session(member, verified: true)

        expect(indicators(view:)).to eq({})
      end

      it "hides it from a signed out visitor in the #{view} view" do
        expect(indicators(view:)).to eq({})
      end
    end

    it "labels the list column only for managers and staff" do
      get(:team, params: { event_id: event.slug, view: "list" })
      expect(Nokogiri::HTML5(response.body).css("thead th").map(&:text)).not_to include("Two-factor")

      create_session(create(:user, :make_admin), verified: true)
      get(:team, params: { event_id: event.slug, view: "list" })
      expect(Nokogiri::HTML5(response.body).css("thead th").map(&:text)).to include("Two-factor")
    end
  end

  describe "#async_sub_organization_balance" do
    render_views

    let_it_be(:parent) { create(:event, is_public: true) }
    let_it_be(:transparent_sub) { create(:event, :with_positive_balance, parent:, is_public: true) }
    let_it_be(:private_sub) { create(:event, :with_positive_balance, parent:, is_public: false) }

    it "sums only transparent sub-organizations for a signed out visitor", :aggregate_failures do
      get(:async_sub_organization_balance, params: { event_id: parent.slug })

      expect(response.body).to include(money(transparent_sub.balance_available_v2_cents))
      expect(response.body).not_to include(
        money(transparent_sub.balance_available_v2_cents + private_sub.balance_available_v2_cents)
      )
    end

    it "sums every sub-organization for an organizer of the parent" do
      sign_in_organizer_of(parent)

      get(:async_sub_organization_balance, params: { event_id: parent.slug })

      expect(response.body).to include(
        money(transparent_sub.balance_available_v2_cents + private_sub.balance_available_v2_cents)
      )
    end

    it "rolls up every visible descendant, not only the direct sub-organizations" do
      fund(create(:event, parent: create(:event, parent: private_sub, is_public: false), is_public: false), 250)
      sign_in_organizer_of(parent)

      get(:async_sub_organization_balance, params: { event_id: parent.slug })

      expect(response.body).to include(
        money(transparent_sub.balance_available_v2_cents + private_sub.balance_available_v2_cents + 250)
      )
    end

    it "leaves out a transparent descendant nested under a private one for a signed out visitor" do
      fund(create(:event, parent: transparent_sub, is_public: true), 250)
      fund(create(:event, parent: private_sub, is_public: true), 500)

      get(:async_sub_organization_balance, params: { event_id: parent.slug })

      expect(response.body).to include(money(transparent_sub.balance_available_v2_cents + 250))
    end

    it "sums only the matching sub-organizations when searching", :aggregate_failures do
      fund(create(:event, parent: transparent_sub, is_public: true), 250)

      get(:async_sub_organization_balance, params: { event_id: parent.slug, q: transparent_sub.name })

      expect(response.body).to include(money(transparent_sub.balance_available_v2_cents))
      expect(response.body).not_to include(money(transparent_sub.balance_available_v2_cents + 250))
    end
  end

  describe "#async_sub_organization_balances" do
    let_it_be(:parent) { create(:event, is_public: true) }
    let_it_be(:transparent_sub) { create(:event, :with_positive_balance, parent:, is_public: true) }
    let_it_be(:private_sub) { create(:event, :with_positive_balance, parent:, is_public: false) }

    it "returns a balance for each requested descendant" do
      grandchild = create(:event, :with_positive_balance, parent: transparent_sub, is_public: true)

      get(:async_sub_organization_balances,
          params: { event_id: parent.slug, ids: [transparent_sub.public_id, grandchild.public_id] },
          format: :json)

      expect(response.parsed_body).to eq(
        transparent_sub.public_id => {
          "balance"                  => dollars(transparent_sub.ledger.available_balance_cents),
          "sub_organization_balance" => dollars(grandchild.ledger.available_balance_cents)
        },
        grandchild.public_id      => { "balance" => dollars(grandchild.ledger.available_balance_cents) }
      )
    end

    it "rolls each sub-organization balance up through every level beneath it" do
      child = create(:event, parent: transparent_sub, is_public: true)
      grandchild = create(:event, parent: child, is_public: true)
      fund(child, 200)
      fund(grandchild, 400)

      get(:async_sub_organization_balances,
          params: { event_id: parent.slug, ids: [transparent_sub.public_id, child.public_id, grandchild.public_id] },
          format: :json)

      expect(response.parsed_body.transform_values { |amounts| amounts["sub_organization_balance"] }).to eq(
        transparent_sub.public_id => dollars(600),
        child.public_id           => dollars(400),
        grandchild.public_id      => nil
      )
    end

    it "leaves a private descendant out of the roll-up for a signed out visitor" do
      fund(create(:event, parent: transparent_sub, is_public: true), 200)
      fund(create(:event, parent: transparent_sub, is_public: false), 400)

      get(:async_sub_organization_balances,
          params: { event_id: parent.slug, ids: [transparent_sub.public_id] },
          format: :json)

      expect(response.parsed_body.dig(transparent_sub.public_id, "sub_organization_balance")).to eq(dollars(200))
    end

    it "skips a private descendant for a signed out visitor" do
      get(:async_sub_organization_balances,
          params: { event_id: parent.slug, ids: [transparent_sub.public_id, private_sub.public_id] },
          format: :json)

      expect(response.parsed_body.keys).to eq([transparent_sub.public_id])
    end

    it "returns a private descendant for an organizer of the parent" do
      sign_in_organizer_of(parent)

      get(:async_sub_organization_balances,
          params: { event_id: parent.slug, ids: [private_sub.public_id] },
          format: :json)

      expect(response.parsed_body.keys).to eq([private_sub.public_id])
    end
  end

  describe "#transactions_list" do
    let_it_be(:event) { create(:event, is_public: true) }

    context "with a comment on a transaction's ledger item" do
      render_views

      it "counts it in the row's badge" do
        create_session(create(:user, :make_admin), verified: true)
        hcb_code = create(:canonical_pending_transaction, event:, amount_cents: -1000).local_hcb_code
        create(:comment, commentable: hcb_code.ledger_item)

        get(:transactions_list, params: { event_id: event.slug })

        expect(Nokogiri::HTML5(response.body).at_css(".list-badge[aria-label='1 comment']")).to be_present
      end
    end

    it "serves the unfiltered list to an anonymous reader" do
      get(:transactions_list, params: { event_id: event.slug })

      expect(response).to have_http_status(:success)
    end

    it "rejects a filter from an anonymous reader before reaching the transaction engines" do
      expect(TransactionGroupingEngine::Transaction::All).not_to receive(:new)
      expect(PendingTransactionEngine::PendingTransaction::All).not_to receive(:new)

      get(:transactions_list, params: { event_id: event.slug, direction: "revenue" })

      expect(response).to have_http_status(:bad_request)
    end

    it "rejects every filter param from an anonymous reader" do
      SetLedgerFilters::FILTER_PARAMS.each do |param|
        get(:transactions_list, params: { event_id: event.slug, param => "x" })

        expect(response).to have_http_status(:bad_request), "expected #{param} to be rejected"
      end
    end

    it "allows a filter from a signed-in organizer" do
      sign_in_organizer_of(event)

      get(:transactions_list, params: { event_id: event.slug, direction: "revenue" })

      expect(response).to have_http_status(:success)
    end
  end

  describe "#show" do
    render_views

    it "emits only the organization's Open Graph image for a public organization" do
      event = create(:event, is_public: true)

      get(:show, params: { id: event.slug })

      images = Nokogiri::HTML5(response.body).css("meta[property='og:image']").map { |tag| tag["content"] }
      expect(images).to eq(["https://hcb-og.hackclub.com/api/embeds/#{event.slug}"])
    end

    it "gives Slack's link expander the square Open Graph image" do
      event = create(:event, is_public: true)
      request.headers["User-Agent"] = "Slackbot-LinkExpanding 1.0 (+https://api.slack.com/robots)"

      get(:show, params: { id: event.slug })

      page = Nokogiri::HTML5(response.body)
      expect(page.at_css("meta[property='og:image']")["content"]).to eq("https://hcb-og.hackclub.com/api/square-embed/#{event.slug}")
      expect(page.at_css("meta[name='twitter:image']")["content"]).to eq("https://hcb-og.hackclub.com/api/square-embed/#{event.slug}")
    end

    context "when the viewer is an auditor" do
      it "renders the mission statement when the event has a description" do
        admin = create(:user, :make_admin)
        event = create(:event, description: "Run neat events for students")

        create_session(admin, verified: true)

        get(:show, params: { id: event.slug })

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Run neat events for students")
      end

      it "omits the mission statement when the event has no description" do
        admin = create(:user, :make_admin)
        event = create(:event, description: nil)

        create_session(admin, verified: true)

        get(:show, params: { id: event.slug })

        expect(response).to have_http_status(:ok)
        expect(response.body).not_to include("Mission statement")
      end
    end

    it "does not render the mission statement for non-auditor visitors" do
      event = create(:event, description: "Run neat events for students")

      get(:show, params: { id: event.slug })

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("Mission statement")
      expect(response.body).not_to include("Run neat events for students")
    end

    it "does not offer to create an account number for a Playground Mode organization" do
      user = create(:user)
      event = create(:event, :demo_mode)
      create(:organizer_position, user:, event:, role: :manager)
      create_session(user, verified: true)

      get(:show, params: { id: event.slug })

      modal = Nokogiri::HTML5(response.body).at_css("#account_number")
      expect(modal.text).to include("Unavailable in Playground Mode")
      expect(modal.at_css("form[action='#{event_column_account_number_path(event)}']")).to be_nil
    end

    describe "the insights timeframe" do
      let_it_be(:event) { create(:event, is_public: true, created_at: 2.years.ago) }

      def insights
        Nokogiri::HTML5(response.body).at_css("turbo-frame#insights")
      end

      def chart_sources
        %w[money_flow merchants categories tags users].map { |id| insights.at_css("turbo-frame##{id}")["src"] }
      end

      it "shows every chart for all time by default" do
        get(:show, params: { id: event.slug })

        expect(insights.at_css("[data-menu-target='toggle']").text.strip).to eq("All time")
        expect(chart_sources).to all(satisfy { |src| !src.include?("timeframe") })

        links = insights.css("a[data-turbo-frame='insights']").map { |link| [link.text, link["href"]] }
        expect(links).to eq([
                              ["All time", event_path(event)],
                              ["Past year", event_path(event, timeframe: "Past year")],
                              ["Past month", event_path(event, timeframe: "Past month")],
                            ])
      end

      it "passes the chosen timeframe to the label and every chart" do
        get(:show, params: { id: event.slug, timeframe: "Past month" })

        expect(insights.at_css("[data-menu-target='toggle']").text.strip).to eq("Past month")
        expect(chart_sources).to all(end_with("?timeframe=Past+month"))
      end

      it "renders the insights frame alone when a timeframe link navigates it" do
        request.headers["Turbo-Frame"] = "insights"
        get(:show, params: { id: event.slug, timeframe: "Past year" })

        expect(response).to have_http_status(:ok)
        expect(Nokogiri::HTML5.fragment(response.body).element_children.map { |el| [el.name, el["id"]] }).to eq([["turbo-frame", "insights"]])
        expect(insights.at_css("[data-menu-target='toggle']").text.strip).to eq("Past year")
        expect(chart_sources).to all(end_with("?timeframe=Past+year"))
      end

      it "offers calendar years with enough transactions" do
        Rails.cache.clear
        create_list(:ledger_item, 10).each do |ledger_item|
          Ledger::Mapping.create!(ledger: event.ledger, ledger_item:, on_primary_ledger: true)
          ledger_item.update_columns(datetime: Time.zone.local(2025, 6, 1), ct_count: 1)
        end

        get(:show, params: { id: event.slug, timeframe: "2025" })

        expect(insights.css("a[data-turbo-frame='insights']").map(&:text)).to include("2025")
        expect(insights.at_css("[data-menu-target='toggle']").text.strip).to eq("2025")
        expect(chart_sources).to all(end_with("?timeframe=2025"))
      end

      it "ignores a timeframe it doesn't know" do
        get(:show, params: { id: event.slug, timeframe: "Past decade" })

        expect(insights.at_css("[data-menu-target='toggle']").text.strip).to eq("All time")
        expect(chart_sources).to all(satisfy { |src| !src.include?("timeframe") })
      end
    end
  end

  describe "#money_flow_chart" do
    render_views

    let_it_be(:event) { create(:event, is_public: true) }

    def add_item(amount_cents, linked_object_type: nil)
      item = create(:ledger_item)
      Ledger::Mapping.create!(ledger: event.ledger, ledger_item: item, on_primary_ledger: true)
      item.update_columns(amount_cents:, linked_object_type:, datetime: Time.current, ct_count: 1)
    end

    def figures
      Nokogiri::HTML5.fragment(response.body).css("span.font-bold").map { |span| span.text.strip }
    end

    it "renders a public organization's money flow when signed out" do
      add_item(15_30, linked_object_type: "Invoice")

      get(:money_flow_chart, params: { event_id: event.slug })

      expect(response).to have_http_status(:ok)
      expect(figures).to include("$15.30")
    end

    it "denies a signed-out visitor a private organization's money flow" do
      private_event = create(:event, is_public: false)
      expect(BreakdownEngine::MoneyFlow).not_to receive(:new)

      get(:money_flow_chart, params: { event_id: private_event.slug })

      expect(response).to redirect_to(auth_users_path(return_to: request.url, require_reload: true))
    end

    [Event::Plan::HackClubHQ, Event::Plan::HackClubAffiliate].each do |plan|
      it "returns an empty frame for #{plan.name.demodulize} orgs without running the queries when the flipper isn't enabled" do
        hq_event = create(:event, is_public: true, plan_type: plan)
        user = create(:user)
        create(:organizer_position, user:, event: hq_event, role: :manager)
        create_session(user, verified: true)
        expect(BreakdownEngine::MoneyFlow).not_to receive(:new)

        get(:money_flow_chart, params: { event_id: hq_event.slug })

        expect(response).to have_http_status(:ok)
        expect(response.body).to eq('<turbo-frame id="money_flow"></turbo-frame>')
      end

      it "shows #{plan.name.demodulize} money flow to users with view_hq_income_and_expenses enabled" do
        hq_event = create(:event, is_public: true, plan_type: plan)
        user = create(:user)
        create_session(user, verified: true)
        Flipper.enable_actor(:view_hq_income_and_expenses, user)
        item = create(:ledger_item)
        Ledger::Mapping.create!(ledger: hq_event.ledger, ledger_item: item, on_primary_ledger: true)
        item.update_columns(amount_cents: 15_30, linked_object_type: "Invoice", datetime: Time.current, ct_count: 1)

        get(:money_flow_chart, params: { event_id: hq_event.slug })

        expect(figures).to include("$15.30")
      end
    end

    it "shows the empty state when no money has moved" do
      get(:money_flow_chart, params: { event_id: event.slug })

      expect(response.body).to include("It's quiet here...")
    end

    it "shows the totals when inflows and outflows of one type cancel out" do
      add_item(100_00, linked_object_type: "AchTransfer")
      add_item(-100_00, linked_object_type: "AchTransfer")

      get(:money_flow_chart, params: { event_id: event.slug })

      expect(response.body).not_to include("It's quiet here...")
      expect(figures).to eq(["Net cashflow", "$0.00", "Money in", "$100.00", "Money out", "$100.00"])
    end

    it "treats year 0 as all time instead of erroring" do
      get(:money_flow_chart, params: { event_id: event.slug, timeframe: "0000" })

      expect(response).to have_http_status(:ok)
    end

    it "formats net cashflow, money in, and money out the same way" do
      add_item(15_30)
      add_item(-2_75)

      get(:money_flow_chart, params: { event_id: event.slug })

      expect(figures).to eq(["Net cashflow", "$12.55", "Money in", "$15.30", "Money out", "$2.75"])
    end
  end

  describe "#balance_chart" do
    render_views

    let_it_be(:event) { create(:event, is_public: true) }

    it "renders a public organization's balance when signed out" do
      get(:balance_chart, params: { event_id: event.slug })

      expect(response).to have_http_status(:ok)
      expect(Nokogiri::HTML5.fragment(response.body).at_css("turbo-frame#balance_chart svg#balance-chart")).to be_present
    end

    it "denies a signed-out visitor a private organization's balance" do
      private_event = create(:event, is_public: false)

      get(:balance_chart, params: { event_id: private_event.slug })

      expect(response).to redirect_to(auth_users_path(return_to: request.url, require_reload: true))
    end
  end

  describe "account numbers" do
    render_views

    let_it_be(:event) { create(:event) }

    before do
      allow(ColumnService).to receive(:post).and_return(
        "id"             => "acno_test",
        "account_number" => "987654321012",
        "routing_number" => "121145349",
        "bic"            => "CLNOUS66"
      )
      event.create_column_account_number!
    end

    describe "#account_number" do
      it "shows masked numbers with an eye that generates the account number when there isn't one yet", :aggregate_failures do
        event.column_account_number.destroy!
        sign_in_organizer_of(event)

        get(:account_number, params: { id: event.slug })

        expect(response).to have_http_status(:ok)
        expect(response.body).not_to include("987654321012")

        page = Nokogiri::HTML5(response.body)
        details = page.at_css("turbo-frame#account_number_details")
        expect(details.text).to include("•" * 12).and include("•" * 9).and include("deposit-only")
        generate = details.at_css("form[action='#{event_column_account_number_path(event)}'][method='post']")
        expect(generate.at_css("button")["aria-label"]).to eq("Show account number")
        expect(details.at_css("a[href^='#{reveal_account_number_event_path(event)}']")).to be_nil

        modal = page.at_css("turbo-frame#account_number_modal")
        expect(modal.text).to include("Receive-only").and include("•" * 12).and include("•" * 8)
        expect(modal.at_css("form[action='#{event_column_account_number_path(event)}'][method='post'] button")["aria-label"]).to eq("Show account number")
        expect(modal.at_css("form[action='#{event_column_account_number_path(event)}'] input[name='_method']")).to be_nil
        expect(page.text).to include("No transactions yet")
      end

      it "leaves the account number out of the page until someone clicks the eye", :aggregate_failures do
        sign_in_organizer_of(event)

        get(:account_number, params: { id: event.slug })

        expect(response).to have_http_status(:ok)
        expect(response.body).not_to include("987654321012")

        page = Nokogiri::HTML5(response.body)
        inline_eye = page.at_css("turbo-frame#account_number_reveal a[href='#{reveal_account_number_event_path(event, show_details: "true")}']")
        expect(inline_eye["aria-label"]).to eq("Show account number")
        expect(inline_eye["data-turbo-stream"]).to be_present
        expect(page.at_css("turbo-frame#account_number_modal_reveal a[href='#{reveal_account_number_event_path(event, show_details: "true")}']")).to be_present
      end
    end

    describe "#reveal_account_number" do
      it "streams the account number into both the inline frame and the modal's, each with an eye to hide it again", :aggregate_failures do
        sign_in_organizer_of(event)

        get(:reveal_account_number, params: { id: event.slug, show_details: "true" }, format: :turbo_stream)

        expect(response).to have_http_status(:ok)
        expect(response.media_type).to eq(Mime[:turbo_stream])
        streams = Nokogiri::HTML5.fragment(response.body).css("turbo-stream[action='replace']")
        expect(streams.map { |stream| stream["target"] }).to eq(%w[account_number_reveal account_number_modal_reveal])

        inline, modal = streams.map { |stream| Nokogiri::HTML5.fragment(stream.at_css("template").inner_html) }
        expect(inline.at_css("turbo-frame#account_number_reveal [data-controller='clipboard']")["data-clipboard-text-value"]).to eq("987654321012")
        expect(inline.at_css("[data-controller='clipboard']")["class"]).to include("tooltipped--n")
        expect(modal.at_css("turbo-frame#account_number_modal_reveal [data-controller='clipboard']")["data-clipboard-text-value"]).to eq("987654321012")
        expect(modal.at_css("[data-controller='clipboard']")["class"]).to include("tooltipped--s")
        [inline, modal].each do |frame|
          expect(frame.at_css("a[href='#{reveal_account_number_event_path(event, show_details: "false")}']")["aria-label"]).to eq("Hide account number")
        end
      end

      it "hides the account number in both places when the eye is clicked a second time", :aggregate_failures do
        sign_in_organizer_of(event)

        get(:reveal_account_number, params: { id: event.slug, show_details: "false" }, format: :turbo_stream)

        expect(response).to have_http_status(:ok)
        expect(response.body).not_to include("987654321012")
        streams = Nokogiri::HTML5.fragment(response.body).css("turbo-stream[action='replace']")
        expect(streams.map { |stream| stream["target"] }).to eq(%w[account_number_reveal account_number_modal_reveal])
        streams.each do |stream|
          expect(stream.inner_html).to include(reveal_account_number_event_path(event, show_details: "true"))
        end
      end

      it "sends a plain page request back to the account number page" do
        sign_in_organizer_of(event)

        get(:reveal_account_number, params: { id: event.slug, show_details: "true" })

        expect(response).to redirect_to(account_number_event_path(event))
      end

      it "doesn't reveal the account number to someone outside the organization", :aggregate_failures do
        create_session(create(:user), verified: true)

        get(:reveal_account_number, params: { id: event.slug, show_details: "true" }, format: :turbo_stream)

        expect(flash[:error]).to eq("You are not authorized to perform this action.")
        expect(response.body).not_to include("987654321012")
      end
    end
  end

  # A zero-percent revenue fee doesn't mean an organization owes nothing: it can
  # still be charged a fee by hand (Fee's `manual` reason), and that balance is
  # real money it owes. The ledger short-circuited on `revenue_fee > 0` before
  # working the balance out, so those orgs never saw the fee they'd been charged.
  describe "the pending fiscal sponsorship fee row" do
    render_views

    let_it_be(:admin) { create(:user, :make_admin) }
    # The event factory's default plan is fee-waived — a zero revenue fee.
    let_it_be(:event) { create(:event) }

    before do
      create_session(admin, verified: true)

      # The row renders alongside the table, which only renders with an item in it.
      item = create(:ledger_item, custom_memo: "A transaction", datetime: Time.current)
      Ledger::Mapping.create!(ledger: event.ledger, ledger_item: item, on_primary_ledger: true)
      item.update_columns(amount_cents: 1_000, ct_count: 1)
    end

    # The row's own markup, rather than its label: "Fiscal sponsorship fee" also
    # renders unconditionally as an option in the type filter menu.
    fee_row = '<tr class="transaction transaction--negative muted">'

    it "shows a manually charged fee an organization still owes" do
      expect(event.revenue_fee).to eq(0)
      event.fees.create!(memo: "Manually charged fee", amount_cents_as_decimal: 500, event_sponsorship_fee: 0, reason: :manual)

      get(:ledger, params: { event_id: event.slug })

      expect(response.body).to include(fee_row)
      expect(response.body).to include("-$5.00")
    end

    it "shows nothing when there's no fee outstanding" do
      get(:ledger, params: { event_id: event.slug })

      expect(response.body).not_to include(fee_row)
    end
  end

  describe "#g_suite_overview" do
    render_views

    let_it_be(:event) { create(:event) }
    let(:g_suite) { create(:g_suite, event:, aasm_state: :verified) }

    before do
      # The verify service does live DNS lookups; the panel only needs a result hash.
      allow_any_instance_of(GSuiteService::Verify).to receive(:results).and_return({})
      # Skips the Airtable waitlist lookup.
      Flipper.enable(:google_workspace, event)
      sign_in_organizer_of(event)
    end

    it "renders the account actions for an accepted account" do
      account = create(:g_suite_account, g_suite:, accepted_at: Time.current)

      get(:g_suite_overview, params: { event_id: event.slug })

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(account.address)
      expect(response.body).to include("Reset password")
    end

    it "hides the account actions for an account still under review" do
      account = create(:g_suite_account, g_suite:, accepted_at: nil)

      get(:g_suite_overview, params: { event_id: event.slug })

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(account.address)
      expect(response.body).not_to include("Reset password")
    end

    context "as an admin" do
      before { create_session(create(:user, :make_admin), verified: true) }

      it "renders the admin inspector for the active G Suite" do
        g_suite

        get(:g_suite_overview, params: { event_id: event.slug })

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Inspect \"g_suite\" record")
      end

      it "renders the setup form without an inspector when there is no G Suite" do
        get(:g_suite_overview, params: { event_id: event.slug })

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("already own")
        expect(response.body).not_to include("Inspect \"nil_class\" record")
      end

      it "ignores a deleted G Suite" do
        g_suite.destroy!

        get(:g_suite_overview, params: { event_id: event.slug })

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("already own")
        expect(response.body).not_to include("Inspect \"")
      end
    end

    context "without the google_workspace flag" do
      before do
        Flipper.disable(:google_workspace, event)
        allow(GWaitlistTable).to receive(:all).and_return([])
      end

      it "renders the waitlist when there is no G Suite" do
        get(:g_suite_overview, params: { event_id: event.slug })

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Join the waitlist")
      end

      it "renders the existing G Suite instead of the waitlist" do
        g_suite

        get(:g_suite_overview, params: { event_id: event.slug })

        expect(response).to have_http_status(:ok)
        expect(response.body).to include(g_suite.domain)
        expect(response.body).not_to include("Join the waitlist")
      end
    end
  end

  describe "#users_filter" do
    render_views

    let_it_be(:organizer) { create(:user, full_name: "Olive Organizer") }
    let_it_be(:author) { create(:user, full_name: "Aaron Author") }
    let_it_be(:event) { create(:event) }

    before do
      create(:organizer_position, user: organizer, event:)
      item = create(:ledger_item, datetime: Time.current)
      Ledger::Mapping.create!(ledger: event.ledger, ledger_item: item, on_primary_ledger: true)
      # `author_id` is derived on refresh, so set it after mapping
      item.update_columns(author_id: author.id)
    end

    it "lists the ledger's authors and the organization's members, keeping the other filters in the links" do
      create_session(organizer, verified: true)

      get(:users_filter, params: { event_id: event.slug, user: author.friendly_id, direction: "expenses" })

      links = Nokogiri::HTML5(response.body).css("turbo-frame#users_filter a")
      expect(links.map { |link| link.text.strip }).to eq(["Aaron Author", "Olive Organizer"])
      expect(links.first["href"]).to eq(event_ledger_path(event, direction: "expenses", page: 1, user: author.friendly_id))
      expect(links.first["class"]).to include("menu__action--active")
      expect(links.last["class"]).not_to include("menu__action--active")
      expect(response.headers["Cache-Control"]).to eq("max-age=300, private")
    end

    it "is not available signed out" do
      event.update!(is_public: true)

      get(:users_filter, params: { event_id: event.slug })

      expect(response).to have_http_status(:not_found)
    end
  end
end
