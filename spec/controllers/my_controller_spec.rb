# frozen_string_literal: true

require "rails_helper"

RSpec.describe MyController do
  render_views

  def sign_in_unverified
    user = create(:user, verified: false, full_name: "Unverified Probe")
    user_session = User::Session.create!(
      user:,
      verified: false,
      session_token: SecureRandom.urlsafe_base64,
      expiration_at: 7.days.from_now,
    )
    cookies.encrypted[:session_token] = {
      value: user_session.session_token,
      expires: User::Session::MAX_SESSION_DURATION.from_now,
      httponly: true,
    }
    user_session
  end

  def sign_in_verified(user = create(:user))
    user_session = User::Session.create!(
      user:,
      verified: true,
      session_token: SecureRandom.urlsafe_base64,
      expiration_at: 7.days.from_now,
    )
    cookies.encrypted[:session_token] = {
      value: user_session.session_token,
      expires: User::Session::MAX_SESSION_DURATION.from_now,
      httponly: true,
    }
    user
  end

  def create_incomplete_payout_method(legal_entity)
    legal_entity.payout_methods.create!(default: true, details: create(:wise_transfer_payout_method_details)).tap do |payout_method|
      payout_method.details.update!(recipient_birthday: nil)
    end
  end

  describe "GET #cards" do
    it "renders for an unverified user" do
      sign_in_unverified

      get :cards

      expect(response).to have_http_status(:ok)
    end

    context "for a verified user" do
      let_it_be(:user) { create(:user) }
      let_it_be(:cardholder) { create(:stripe_cardholder, user:) }
      let_it_be(:zebra) { create(:event, name: "Zebra Club") }
      let_it_be(:aardvark) { create(:event, name: "aardvark Society") }

      before { sign_in_verified(user) }

      def ivar(name) = controller.instance_variable_get(:"@#{name}")

      def create_card(event: zebra, **attributes)
        create(:stripe_card, :with_stripe_id, stripe_cardholder: cardholder, event:, **attributes)
      end

      def searched_cards
        ivar(:stripe_cards).to_a
      end

      it "lists the user's cards grouped by organization, sorted by name" do
        zebra_card = create_card(name: "Zebra card")
        aardvark_card = create_card(event: aardvark)
        aardvark_canceled = create_card(event: aardvark, stripe_status: "canceled")
        create(:stripe_card, :with_stripe_id, event: zebra)

        get :cards

        expect(response).to have_http_status(:ok)
        expect(ivar(:cards_by_event).keys).to eq([aardvark, zebra])
        expect(ivar(:cards_by_event)[aardvark]).to contain_exactly(aardvark_card, aardvark_canceled)
        expect(ivar(:cards_by_event)[zebra]).to eq([zebra_card])
        expect(response.body).to include("Zebra Club", "aardvark Society", "Zebra card")
        expect(response.parsed_body.at_css("turbo-frame[id^=my_cards_event]")).to be_nil
      end

      it "puts organizations with more active cards first, ignoring inactive ones" do
        3.times { create_card(event: aardvark, stripe_status: "canceled") }
        create_card(event: aardvark)
        2.times { create_card }

        get :cards

        expect(ivar(:cards_by_event).keys).to eq([zebra, aardvark])
      end

      it "counts only active cards in each organization's badge" do
        create_card
        2.times { create_card(stripe_status: "canceled") }

        get :cards

        expect(response.parsed_body.at_css("section .eyebrow + .badge").text).to eq("1")
      end

      context "in the list view" do
        def list_page
          get :cards, params: { view: "list" }
          response.parsed_body
        end

        it "only links cards in organizations the user can still open", :aggregate_failures do
          create(:organizer_position, user:, event: aardvark)
          kept = create_card(event: aardvark)
          left_behind = create_card

          page = list_page

          expect(page.css("a[href='#{stripe_card_path(kept)}']")).to be_present
          expect(page.css("a[href='#{stripe_card_path(left_behind)}'], [data-popover-src*='#{left_behind.hashid}']")).to be_empty
          expect(page.css("tr.clickable").count).to eq(1)
        end

        it "shows a placeholder for cards without a name, including blank ones" do
          create_card(name: nil)
          create_card(name: "")

          expect(list_page.css("tbody tr td:first-child").map { |td| td.text.strip }).to eq(%w[— —])
        end
      end

      it "applies the search and filters" do
        laptop = create_card(name: "Laptop fund", stripe_status: "canceled", card_type: "virtual")
        create_card(name: "Snacks", stripe_status: "canceled", card_type: "virtual")

        get :cards, params: { q: "laptop", status: "canceled", type: "virtual" }

        expect(ivar(:cards_by_event)).to eq(zebra => [laptop])
      end

      it "renders a table when list view is selected" do
        create_card(name: "Laptop fund")
        cookies[:my_cards_view] = "list"

        get :cards

        expect(response.parsed_body.at_css("table.stripe-cards-table")).to be_present
        expect(response.body).to include("Laptop fund")
      end

      it "opens the user's own cards in a popover, in both views", :aggregate_failures do
        card = create_card
        create(:organizer_position, user:, event: zebra)
        src = "[data-popover-src='#{card.popover_path}']"

        get :cards
        expect(response.parsed_body.at_css(".mixed-grid #{src}")).to be_present

        cookies[:my_cards_view] = "list"
        get :cards
        expect(response.parsed_body.at_css("table #{src}")).to be_present
      end

      it "remembers the selected view" do
        get :cards, params: { view: "list" }
        expect(ivar(:view)).to eq("list")
        expect(cookies[:my_cards_view]).to eq("list")

        get :cards, params: { view: "bogus" }
        expect(ivar(:view)).to eq("list")
      end

      it "searches cards by name but not last four digits" do
        laptop = create_card(name: "Laptop fund", last4: "1234")
        create_card(name: "Snacks", last4: "5678")

        get :cards, params: { q: "laptop" }
        expect(searched_cards).to eq([laptop])

        get :cards, params: { q: "5678" }
        expect(searched_cards).to be_empty

        get :cards, params: { q: "nothing matches this" }
        expect(searched_cards).to be_empty
        expect(response.body).to include("No cards found!")
      end

      it "searches cards by card grant purpose" do
        event = create(:event, :with_positive_balance, plan_type: Event::Plan::HackClubAffiliate)
        card = create_card(event:, name: "Generic card")
        create(:card_grant, event:, user:, email: user.email, stripe_card: card, purpose: "Hackathon pizza")
        create_card(name: "Other card")

        get :cards, params: { q: "pizza" }

        expect(response).to have_http_status(:ok)
        expect(searched_cards).to eq([card])
      end

      it "treats LIKE wildcards in the search as literal text" do
        percent = create_card(name: "100% done")
        create_card(name: "1000 club")

        get :cards, params: { q: "100%" }

        expect(searched_cards).to eq([percent])
      end

      it "keeps the status and type filters when searching" do
        get :cards, params: { q: "laptop", status: "canceled", type: "virtual" }

        expect(response).to have_http_status(:ok)
        form = response.parsed_body.css("form").find { |f| f.at_css("input[name='q']") }
        expect(form.at_css("input[type='hidden'][name='status']")["value"]).to eq("canceled")
        expect(form.at_css("input[type='hidden'][name='type']")["value"]).to eq("virtual")
      end
    end
  end

  describe "GET #recurring_donations" do
    def create_recurring_donation(email:, **attrs)
      RecurringDonation.create!(
        event: create(:event),
        name: "Donor",
        email:,
        amount: 1_000,
        stripe_subscription_id: SecureRandom.hex,
        stripe_status: "active",
        stripe_current_period_end: 1.month.from_now,
        **attrs
      )
    end

    it "lists only donations matching the signed in user's normalized email" do
      user = sign_in_verified(create(:user, email: "donor@example.com"))
      mine = create_recurring_donation(email: " Donor@Example.com ")
      other = create_recurring_donation(email: "someone-else@example.com")

      get :recurring_donations

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(ERB::Util.html_escape(mine.event.name))
      expect(response.body).to include(cancel_recurring_donation_path(mine.url_hash))
      expect(response.body).not_to include(ERB::Util.html_escape(other.event.name))
      expect(response.body).not_to include(other.url_hash)
      expect(user.recurring_donations).to contain_exactly(mine)
    end

    it "explains which email donations are matched on when there are none" do
      sign_in_verified(create(:user, email: "donor@example.com"))

      get :recurring_donations

      expect(response.body).to include("You don&#39;t have any recurring donations.")
      expect(response.body).to include("donor@example.com")
    end

    it "does not offer cancellation for an already canceled donation" do
      sign_in_verified(create(:user, email: "donor@example.com"))
      donation = create_recurring_donation(email: "donor@example.com", stripe_status: "canceled", canceled_at: 1.day.ago)

      get :recurring_donations

      expect(response.body).to include(ERB::Util.html_escape(donation.event.name))
      expect(response.body).not_to include(cancel_recurring_donation_path(donation.url_hash))
    end

    it "lists active donations before canceled ones, newest first" do
      sign_in_verified(create(:user, email: "donor@example.com"))
      canceled = create_recurring_donation(email: "donor@example.com", stripe_status: "canceled", canceled_at: 1.day.ago, created_at: 1.day.ago)
      older = create_recurring_donation(email: "donor@example.com", created_at: 2.days.ago)
      newer = create_recurring_donation(email: "donor@example.com")

      get :recurring_donations

      expect(response.body).to match(/#{newer.url_hash}.*#{older.url_hash}.*#{Regexp.escape(ERB::Util.html_escape(canceled.event.name))}/m)
    end

    it "hides subscriptions that never completed checkout" do
      user = sign_in_verified(create(:user, email: "donor@example.com"))
      incomplete = create_recurring_donation(email: "donor@example.com", stripe_status: "incomplete", stripe_current_period_end: nil)
      expired = create_recurring_donation(email: "donor@example.com", stripe_status: "incomplete_expired", stripe_current_period_end: nil)

      get :recurring_donations

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include(incomplete.url_hash)
      expect(response.body).not_to include(expired.url_hash)
      expect(user.recurring_donations).to be_empty
    end

    it "links each donation to its manage page" do
      sign_in_verified(create(:user, email: "donor@example.com"))
      active = create_recurring_donation(email: "donor@example.com")
      canceled = create_recurring_donation(email: "donor@example.com", stripe_status: "canceled", canceled_at: 1.day.ago)

      get :recurring_donations

      expect(response.body).to include(%(href="#{recurring_donation_path(active.url_hash)}"))
      expect(response.body).to include(%(href="#{recurring_donation_path(canceled.url_hash)}"))
    end

    it "matches legacy un-normalized emails once the backfill migration runs" do
      user = sign_in_verified(create(:user, email: "donor@example.com"))
      legacy = create_recurring_donation(email: "donor@example.com")
      # `update_column` would run `normalizes`, so write the legacy value raw.
      RecurringDonation.where(id: legacy.id).update_all(["email = ?", " Donor@Example.com\t\n"])

      expect(user.recurring_donations).to be_empty

      require Rails.root.join("db/migrate/20261129120000_normalize_recurring_donation_emails")
      ActiveRecord::Migration.suppress_messages { NormalizeRecurringDonationEmails.new.migrate(:up) }

      expect(user.recurring_donations.reload).to contain_exactly(legacy)
    end

    it "hides donations to deleted organizations instead of erroring" do
      user = sign_in_verified(create(:user, email: "donor@example.com"))
      kept = create_recurring_donation(email: "donor@example.com")
      orphaned = create_recurring_donation(email: "donor@example.com")
      orphaned.event.update_column(:deleted_at, Time.current)

      get :recurring_donations

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(kept.url_hash)
      expect(response.body).not_to include(orphaned.url_hash)
      expect(user.recurring_donations).to contain_exactly(kept)
    end

    it "only counts donations that went through in the total" do
      sign_in_verified(create(:user, email: "donor@example.com"))
      recurring_donation = create_recurring_donation(email: "donor@example.com")
      { "deposited" => 10_00, "in_transit" => 5_00, "refunded" => 100_00, "failed" => 200_00, "pending" => 300_00 }.each do |aasm_state, amount|
        create(:donation, event: recurring_donation.event, recurring_donation:, amount:, aasm_state:)
      end

      expect(recurring_donation.total_received).to eq(15_00)

      get :recurring_donations

      expect(response.body).to include("$15.00")
      expect(response.body).not_to include("$615.00")
    end

    it "asks donors with a failed payment to update their card" do
      sign_in_verified(create(:user, email: "donor@example.com"))
      donation = create_recurring_donation(email: "donor@example.com", stripe_status: "past_due")

      get :recurring_donations

      expect(response.body).to include("Payment failed")
      expect(response.body).to include("Update your card")
      expect(response.body).to include(cancel_recurring_donation_path(donation.url_hash))
    end

    it "redirects an unverified session to sign in" do
      sign_in_unverified

      get :recurring_donations

      expect(response).to redirect_to(auth_users_path(return_to: request.original_url, require_reload: true))
    end
  end

  describe "GET #reimbursements" do
    it "does not render the authenticated reimbursement-report listing UI for an unverified user" do
      sign_in_unverified

      get :reimbursements

      expect(response.status).to eq(200)
      expect(response.body).to include("Verify your email")
      expect(response.body).not_to include("Your reports")
    end

    it "separates reports assigned to the user, reports open to any manager, and the user's own reports" do
      user = sign_in_verified
      event = create(:event)
      create(:organizer_position, user:, event:, role: :manager)

      other_manager = create(:user)
      create(:organizer_position, user: other_manager, event:, role: :manager)

      assigned = create(:reimbursement_report, event:, reviewer: user, aasm_state: :submitted)
      unassigned = create(:reimbursement_report, event:, aasm_state: :submitted)
      assigned_to_someone_else = create(:reimbursement_report, event:, reviewer: other_manager, aasm_state: :submitted)
      own_submitted = create(:reimbursement_report, user:, event:, aasm_state: :submitted)
      own_draft = create(:reimbursement_report, user:, event:)

      get :reimbursements

      expect(response.body).to include("Assigned to you for review", "Awaiting review", "Your reports")

      sections = controller.instance_variable_get(:@sections)
      expect(sections[:assigned]).to contain_exactly(assigned)
      expect(sections[:unassigned]).to contain_exactly(unassigned)
      expect(sections[:mine]).to contain_exactly(own_submitted, own_draft)
      expect(sections.values.flatten).not_to include(assigned_to_someone_else)
    end

    it "shows unassigned reports from the organizations the manager reviews for" do
      user = sign_in_verified
      reviewing_event = create(:event)
      opted_out_event = create(:event)
      sub_event = create(:event, parent: reviewing_event)
      create(:organizer_position, user:, event: reviewing_event, role: :manager).reimbursement_reviewer_opt_ins.create!(event: sub_event)
      create(:organizer_position, user:, event: opted_out_event, role: :manager).reimbursement_reviewer_opt_ins.destroy_all

      visible = create(:reimbursement_report, event: reviewing_event, aasm_state: :submitted)
      opted_in = create(:reimbursement_report, event: sub_event, aasm_state: :submitted)
      create(:reimbursement_report, event: opted_out_event, aasm_state: :submitted)

      get :reimbursements

      expect(controller.instance_variable_get(:@sections)[:unassigned]).to contain_exactly(visible, opted_in)
    end

    it "flags a payout method that's missing required details" do
      user = sign_in_verified
      create_incomplete_payout_method(user.personal_legal_entity)

      get :reimbursements

      expect(response.body).to include("Your payout method needs attention", "recipient&#39;s date of birth")
    end
  end

  describe "GET #payroll" do
    it "flags a payout method that's missing required details" do
      user = sign_in_verified
      create_incomplete_payout_method(user.personal_legal_entity)

      get :payroll

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Your payout method needs attention", "recipient&#39;s date of birth")
    end
  end

  describe "GET #reimbursements_section" do
    def table_header_and_names
      table = response.parsed_body.at_css("table")
      [table.css("th").last.text.strip, table.css("tbody tr td:nth-child(3)").map { |td| td.text.strip }]
    end

    it "lists reports awaiting review by when they were submitted, not created" do
      user = sign_in_verified
      event = create(:event)
      create(:organizer_position, user:, event:, role: :manager)

      create(:reimbursement_report, event:, reviewer: user, aasm_state: :submitted, name: "Old draft, just submitted", created_at: 90.days.ago, submitted_at: 1.day.ago)
      create(:reimbursement_report, event:, reviewer: user, aasm_state: :submitted, name: "Recent, waiting longer", created_at: 10.days.ago, submitted_at: 5.days.ago)

      get :reimbursements_section, params: { section: "assigned" }

      expect(table_header_and_names).to eq(["Submitted", ["Old draft, just submitted", "Recent, waiting longer"]])
    end

    it "lists the user's own reports by when they were last updated" do
      user = sign_in_verified
      event = create(:event)

      create(:reimbursement_report, user:, event:, name: "Old, recently edited", created_at: 60.days.ago).update_columns(updated_at: 1.day.ago)
      create(:reimbursement_report, user:, event:, name: "New, untouched", created_at: 3.days.ago).update_columns(updated_at: 3.days.ago)

      get :reimbursements_section, params: { section: "mine" }

      expect(table_header_and_names).to eq(["Updated", ["Old, recently edited", "New, untouched"]])
    end
  end

  describe "GET #inbox" do
    render_views(false)

    it "sets @locking_count from card_locking_overdue_charges" do
      user = sign_in_verified
      Flipper.enable(:card_locking)

      get :inbox

      expect(response).to have_http_status(:ok)
      expect(controller.instance_variable_get(:@locking_count)).to eq(user.card_locking_overdue_charges.count)
    end

    it "sets @locking_next_due_at for the card locking callout's countdown" do
      sign_in_verified
      Flipper.enable(:card_locking)
      deadline = 11.hours.from_now
      allow_any_instance_of(User).to receive(:card_locking_next_due_at).and_return(deadline)

      get :inbox

      expect(controller.instance_variable_get(:@locking_next_due_at)).to eq(deadline)
    end

    # The callout is behind the kill switch, so cardholders who cannot see it
    # should not pay for the query behind it.
    it "does not query the next deadline when card locking is off" do
      sign_in_verified
      Flipper.disable(:card_locking)
      expect_any_instance_of(User).not_to receive(:card_locking_next_due_at)

      get :inbox
    end

    describe "grouping" do
      include_context "card locking charges"

      let(:now) { Time.zone.parse("2026-10-10 12:00:00") }

      before do
        travel_to(now)
        # The shared context only enables the enforcement stage flag; the
        # deadline UI is gated on the feature kill switch as well.
        Flipper.enable(:card_locking)
        sign_in_verified(user)
      end

      after { travel_back }

      def ivar(name) = controller.instance_variable_get(:"@#{name}")

      # A regular authorized card charge (HCB-600) with a merchant, so the row
      # renders; returns its ledger item, which is what the inbox lists.
      def create_inbox_charge(receipt_due_at:, settled_at: 2.days.ago, amount_cents: -10_00)
        cardholder = user.stripe_cardholder || create(:stripe_cardholder, user:)
        card = (@inbox_card ||= create(:stripe_card, :with_stripe_id, stripe_cardholder: cardholder, event:))

        raw_stripe_transaction = create(
          :raw_stripe_transaction,
          stripe_card: card,
          stripe_transaction: {
            "id"            => "ipi_#{SecureRandom.hex(6)}",
            "card"          => card.stripe_id,
            "type"          => "capture",
            "authorization" => "iauth_#{SecureRandom.hex(6)}",
            "amount"        => -amount_cents,
            "cardholder"    => cardholder.id,
            # A nil network_id trips the missing-merchant reporter when rendering.
            "merchant_data" => { "name" => "Test Merchant", "category" => "bakeries", "network_id" => "1234567890" },
          },
          created_at: settled_at, updated_at: settled_at, date_posted: settled_at.to_date
        )
        canonical_transaction = create(
          :canonical_transaction, amount_cents:, memo: "Test Merchant", date: settled_at.to_date,
          created_at: settled_at, updated_at: settled_at, transaction_source: raw_stripe_transaction
        )
        create(:canonical_event_mapping, canonical_transaction:, event:)

        canonical_transaction.reload.ledger_item.tap { |item| item.update!(receipt_due_at:) }
      end

      it "lists the cardholder's charges missing a receipt, the same pile card locking counts" do
        charge = create_inbox_charge(receipt_due_at: nil)

        get :inbox

        expect(ivar(:count)).to eq(1)
        expect(ivar(:items).map(&:id)).to eq([charge.id])
        expect(user.card_locking_outstanding_charges.map(&:id)).to eq([charge.id])
      end

      it "falls back to card grouping when nothing outstanding has a deadline" do
        create_inbox_charge(receipt_due_at: nil)

        get :inbox

        expect(ivar(:count)).to eq(1)
        expect(ivar(:groupable_by_due_date)).to eq(false)
        expect(ivar(:grouping)).to eq("card")
      end

      it "ignores an explicit due date grouping when nothing has a deadline" do
        create_inbox_charge(receipt_due_at: nil)

        get :inbox, params: { group: "due_date" }

        expect(ivar(:grouping)).to eq("card")
      end

      it "groups an undated pile by card however many pages it spans" do
        2.times { create_inbox_charge(receipt_due_at: nil) }

        get :inbox, params: { per: 1 }

        expect(ivar(:groupable_by_due_date)).to eq(false)
        expect(ivar(:grouping)).to eq("card")
        expect(ivar(:items).size).to eq(1)
      end

      # The enforcement stage flags that materialize receipt_due_at are a
      # separate axis from the kill switch gating the deadline UI.
      it "keeps deadlines hidden while the card locking feature is off" do
        Flipper.disable(:card_locking)
        create_inbox_charge(receipt_due_at: 1.day.from_now)

        get :inbox

        expect(ivar(:groupable_by_due_date)).to eq(false)
        expect(ivar(:grouping)).to eq("card")
        expect(ivar(:due_date_groups)).to be_nil
      end

      it "defaults to due date grouping once something has a deadline" do
        create_inbox_charge(receipt_due_at: 1.day.from_now)

        get :inbox

        expect(ivar(:groupable_by_due_date)).to eq(true)
        expect(ivar(:grouping)).to eq("due_date")
        expect(ivar(:due_date_groups).keys).to eq([now.to_date + 1])
      end

      it "honours an explicit card grouping" do
        create_inbox_charge(receipt_due_at: 1.day.from_now)

        get :inbox, params: { group: "card" }

        expect(ivar(:grouping)).to eq("card")
        expect(ivar(:due_date_groups)).to be_nil
      end

      it "honours a card grouping request when the pile spans pages" do
        2.times { create_inbox_charge(receipt_due_at: 1.day.from_now) }

        get :inbox, params: { per: 1, group: "card" }

        expect(ivar(:grouping)).to eq("card")
        expect(ivar(:due_date_groups)).to be_nil
      end

      it "falls back to the default rather than trusting an unknown grouping" do
        create_inbox_charge(receipt_due_at: 1.day.from_now)

        get :inbox, params: { group: "../../etc/passwd" }

        expect(ivar(:grouping)).to eq("due_date")
      end

      it "sorts soonest deadline first and pushes deadline-less charges to the end" do
        soon = create_inbox_charge(receipt_due_at: 1.day.from_now)
        later = create_inbox_charge(receipt_due_at: 5.days.from_now)
        undated = create_inbox_charge(receipt_due_at: nil)

        get :inbox

        expect(ivar(:items).map(&:id)).to eq([soon.id, later.id, undated.id])
        expect(ivar(:due_date_groups).keys.last).to eq(:none)
      end

      describe "rendering" do
        render_views

        it "renders a section per due date group, with the org on each row" do
          create_inbox_charge(receipt_due_at: 1.day.ago)
          create_inbox_charge(receipt_due_at: 1.day.from_now)

          get :inbox

          expect(response).to have_http_status(:ok)
          expect(response.body).to include("Overdue", "Due tomorrow")
          # Rows from several orgs share one table here, so each needs its org.
          expect(response.body).to include("transaction__event")
          expect(response.body).to include(ERB::Util.html_escape(event.name))
          expect(response.body).to include("By due date", "By card")
        end

        it "omits the grouping tabs when there are no deadlines to group by" do
          create_inbox_charge(receipt_due_at: nil)

          get :inbox

          expect(response).to have_http_status(:ok)
          expect(response.body).not_to include("By due date")
          # The org lives in the card section header instead, not on every row.
          expect(response.body).not_to include("transaction__event")
        end

        it "labels a group that spills onto other pages with the on-page count" do
          2.times { create_inbox_charge(receipt_due_at: 1.day.ago) }

          get :inbox, params: { per: 1 }

          expect(response.body).to include("1 of 2 transactions")
        end

        # The "Create tag" link needs the create_tag modal of an org page, and
        # the inbox lists charges across orgs, so a row's menu offers only the
        # org's tags: no link, and no divider dangling where it would go.
        describe "add-tag menu" do
          before { create(:organizer_position, user:, event:, role: :member) }

          it "offers the org's tags without a Create tag link or its divider" do
            event.tags.create!(label: "Snacks", emoji: "🍕", color: "muted")
            charge = create_inbox_charge(receipt_due_at: nil)

            get :inbox

            expect(response.body).to include("+ Add tag")
            expect(response.body).to include(ERB::Util.html_escape(ledger_item_tag_menu_path(charge, create_tag: false)))
            expect(response.body).not_to include("Create tag")
            expect(response.body).not_to include("tags__divider")
          end

          it "omits the menu when the org has no tags to offer" do
            create_inbox_charge(receipt_due_at: nil)

            get :inbox

            expect(response.body).not_to include("+ Add tag")
          end
        end

        # Each group goes through the shared ledger partial, but without its
        # turbo frame (several share the page) and without its paginator (the
        # page is paginated once, below every group).
        it "renders each group as a frameless ledger table, paginated once" do
          create_inbox_charge(receipt_due_at: 1.day.ago)
          create_inbox_charge(receipt_due_at: 1.day.from_now)

          get :inbox, params: { per: 1 }

          page = response.parsed_body
          expect(page.css("table thead th").map(&:text).map(&:strip)).to include("Memo")
          expect(page.css("tr.transaction").size).to eq(1)
          expect(page.css("turbo-frame#ledger")).to be_empty
          expect(page.css("nav[aria-label='Pagination']").size).to eq(1)
        end
      end

      it "counts a group across every page, not just the page being shown" do
        2.times { create_inbox_charge(receipt_due_at: 1.day.ago) }

        get :inbox, params: { per: 1 }

        expect(ivar(:due_date_groups)[:overdue].size).to eq(1)
        expect(ivar(:due_date_group_counts)[:overdue]).to eq(2)
      end
    end
  end

  describe "GET #missing_receipts_list" do
    render_views
    include_context "card locking charges"

    before { sign_in_verified(user) }

    it "renders the cardholder's charges missing a receipt as ledger rows, with an upload button" do
      # The upload affordance is gated on ReceiptablePolicy#upload?; the shared
      # context's Stripe payload names the cardholder by database id rather than
      # Stripe id, so authorize through membership instead.
      create(:organizer_position, user:, event:)
      charge = create_settled_card_charge(user:, settled_at: 1.day.ago)

      get :missing_receipts_list

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Charges missing receipts", "Upload receipt")
      expect(response.parsed_body.at_css("[id='#{ActionView::RecordIdentifier.dom_id(charge, :receipt_action)}']")).to be_present
    end

    # The list goes through the shared ledger partial, inside the frame the
    # cards page loads it into rather than a second one of its own.
    it "renders the shared ledger table inside the my_missing_receipts_list frame" do
      create(:organizer_position, user:, event:)
      create_settled_card_charge(user:, settled_at: 1.day.ago)

      get :missing_receipts_list

      page = response.parsed_body
      expect(page.css("turbo-frame#ledger")).to be_empty
      expect(page.css("turbo-frame#my_missing_receipts_list table thead th").map(&:text).map(&:strip)).to include("Memo")
      expect(page.css("tr.transaction").size).to eq(1)
      expect(page.css("nav[aria-label='Pagination']")).to be_empty
    end

    it "shows only the latest 10 charges in the cards page preview" do
      create(:organizer_position, user:, event:)
      11.times { |i| create_settled_card_charge(user:, settled_at: (i + 1).days.ago) }

      get :missing_receipts_list, params: { preview: 1 }

      expect(response.parsed_body.css("tr.transaction").size).to eq(10)
      expect(response.body).to include("Showing 10 of 11")

      get :missing_receipts_list

      expect(response.parsed_body.css("tr.transaction").size).to eq(11)
      expect(response.body).not_to include("Showing")
    end

    it "renders nothing when no charge is missing a receipt" do
      get :missing_receipts_list

      expect(response).to have_http_status(:ok)
      expect(response.body).to be_blank
    end
  end

  describe "GET #tasks" do
    render_views

    it "lists the user's incomplete tasks with their transaction memo and link" do
      user = sign_in_verified
      hcb_code = create(:canonical_pending_transaction).local_hcb_code
      Task::Receiptable::Upload.create!(taskable: hcb_code, assignee: user)
      Task::Receiptable::Upload.create!(taskable: hcb_code, assignee: user, complete: true)

      get :tasks

      expect(response).to have_http_status(:ok)
      incomplete = response.parsed_body.css("a[href$='#{hcb_code_path(hcb_code)}']:has(input[type=checkbox]:not([checked]))")
      expect(incomplete.map { |link| link.at_css(".bold").text }).to eq(["Upload receipt for #{hcb_code.memo}"])
    end
  end

  describe "GET #pay" do
    it "renders even when the user has not received any payments" do
      sign_in_verified

      get :pay

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("No payments yet.")
    end

    it "preserves the selected legal entity in payout settings links" do
      user = sign_in_verified
      legal_entity = create(:legal_entity, :business, name: "Hack Club HQ")
      create(:legal_entity_user, user:, legal_entity:)

      get :pay, params: { legal_entity_id: legal_entity.id }

      expect(response).to redirect_to(my_pay_path)
      expect(session[:legal_entity_id]).to eq(legal_entity.id.to_s)

      get :pay

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(settings_payouts_path(legal_entity_id: legal_entity.id))
    end

    it "flags a payout method that's missing required details" do
      user = sign_in_verified
      create_incomplete_payout_method(user.personal_legal_entity)

      get :pay

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Your payout method needs attention", "recipient&#39;s date of birth")
    end

    it "doesn't flag a complete payout method" do
      user = sign_in_verified
      user.personal_legal_entity.payout_methods.create!(default: true, details: create(:wise_transfer_payout_method_details))

      get :pay

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("Your payout method needs attention")
    end
  end
end
