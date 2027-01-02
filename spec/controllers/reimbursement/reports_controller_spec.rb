# frozen_string_literal: true

require "rails_helper"

RSpec.describe Reimbursement::ReportsController do
  include SessionSupport

  describe "bulk CSV invitations" do
    render_views

    let(:event) { create(:event, public_reimbursement_page_enabled: true) }
    let(:user) { create(:user) }

    def csv_upload(content = "email,report_name\ncontributor@example.com,Travel\n")
      Rack::Test::UploadedFile.new(StringIO.new(content), "text/csv", original_filename: "reports.csv")
    end

    context "as a manager" do
      before do
        create(:organizer_position, event:, user:, role: :manager)
        create_session(user, verified: true)
      end

      it "renders the upload form and an uploadable CSV template" do
        get :bulk_upload_form, params: { event_id: event.slug }

        expect(response).to have_http_status(:ok)
        document = Nokogiri::HTML5(response.body)
        expect(document.at_css('form[enctype="multipart/form-data"] input[type="file"][name="csv_file"][required]')).to be_present
        expect(document.at_css('select[name="reviewer_id"]')).to be_nil

        get :bulk_upload_template, params: { event_id: event.slug }

        expect(response.media_type).to eq("text/csv")
        expect(response.headers["Content-Disposition"]).to include("reimbursement_reports_template.csv")
        post :bulk_upload, params: { event_id: event.slug, csv_file: csv_upload(response.body) }

        expect(response).to redirect_to(event_reimbursements_path(event))
        expect(flash[:success]).to eq("Successfully created 1 reimbursement report!")
        expect(event.reimbursement_reports.sole).to have_attributes(name: "Conference expenses", inviter: user, maximum_amount_cents: 50000)
      end

      it "shows row errors and missing-file errors without creating reports" do
        post :bulk_upload, params: { event_id: event.slug, csv_file: csv_upload("email,report_name\ninvalid,Travel\n") }

        expect(response).to have_http_status(:unprocessable_content)
        expect(response.body).to include("Row 2:", "not a valid email address")
        expect(event.reimbursement_reports.count).to eq(0)

        post :bulk_upload, params: { event_id: event.slug }

        expect(response).to have_http_status(:unprocessable_content)
        expect(response.body).to include("Please select a CSV file to upload")
      end

      context "when a reviewer is required" do
        let(:event) { create(:event, reimbursement_reviewer_selection: :required) }

        it "renders eligible reviewers and preserves the selection after a failed upload" do
          reviewer = create(:user)
          create(:organizer_position, :manager, event:, user: reviewer)

          post :bulk_upload, params: {
            event_id: event.slug,
            reviewer_id: reviewer.public_id,
            csv_file: csv_upload("email,report_name\ninvalid,Travel\n")
          }

          expect(response).to have_http_status(:unprocessable_content)
          document = Nokogiri::HTML5(response.body)
          select = document.at_css('select[name="reviewer_id"][required]')
          expect(document.at_css('label[for="reviewer_id"]').text).to eq("Reviewer")
          expect(document.at_css("##{select["aria-describedby"]}").text).to include("all reports")
          expect(select.at_css("option[selected]")["value"]).to eq(reviewer.public_id)
          expect(select.css("option").map { |option| option["value"] }).to include(user.public_id)
        end
      end

      context "when reviewer selection is optional" do
        let(:event) { create(:event, reimbursement_reviewer_selection: :optional) }

        it "renders an optional reviewer with no preference and preserves an explicitly blank selection" do
          post :bulk_upload, params: {
            event_id: event.slug,
            reviewer_id: "",
            csv_file: csv_upload("email,report_name\ninvalid,Travel\n")
          }

          expect(response).to have_http_status(:unprocessable_content)
          document = Nokogiri::HTML5(response.body)
          select = document.at_css('select[name="reviewer_id"]')
          expect(document.at_css('label[for="reviewer_id"]').text).to eq("Reviewer (optional)")
          expect(select["required"]).to be_nil
          expect(select.at_css('option[value=""]').text).to eq("No preference")
          expect(select.css("option[selected]").map { |option| option["value"] }).not_to include(user.public_id)
          expect(select.at_css("option[value='#{user.public_id}']")).to be_present
        end
      end
    end

    [:member, :reader, :outsider].each do |role|
      it "blocks #{role}s from all bulk endpoints even with a public reimbursement page" do
        create(:organizer_position, event:, user:, role:) unless role == :outsider
        create_session(user, verified: true)

        expect {
          get :bulk_upload_form, params: { event_id: event.slug }
          expect(response).to redirect_to(root_path)
          get :bulk_upload_template, params: { event_id: event.slug }
          expect(response).to redirect_to(root_path)
          post :bulk_upload, params: { event_id: event.slug, csv_file: csv_upload }
          expect(response).to redirect_to(root_path)
        }.not_to change(Reimbursement::Report, :count)
        expect(flash[:error]).to eq("You are not authorized to perform this action.")
      end
    end

    it "requires sign-in for the form, template, and upload" do
      get :bulk_upload_form, params: { event_id: event.slug }
      expect(response).to have_http_status(:redirect)
      expect(response.location).to include(auth_users_path)
      get :bulk_upload_template, params: { event_id: event.slug }
      expect(response.location).to include(auth_users_path)

      expect {
        post :bulk_upload, params: { event_id: event.slug, csv_file: csv_upload }
      }.not_to change(Reimbursement::Report, :count)
      expect(response.location).to include(auth_users_path)
    end

    it "blocks demo organizations even for admins" do
      event.update!(demo_mode: true)
      admin = create(:user, :make_admin)
      create_session(admin, verified: true)

      expect {
        post :bulk_upload, params: { event_id: event.slug, csv_file: csv_upload }
      }.not_to change(Reimbursement::Report, :count)
      expect(response).to redirect_to(root_path)
      expect(flash[:error]).to eq("You are not authorized to perform this action.")
    end
  end

  describe "#start" do
    render_views

    def email_field_value(body)
      Nokogiri::HTML5(body).at_css('input[name="reimbursement_report[email]"]')&.[]("value")
    end

    it "prefills the email field when signed in" do
      event = create(:event, public_reimbursement_page_enabled: true)
      user = create(:user, email: "fiona@example.com")
      create_session(user, verified: true)

      get(:start, params: { event_name: event.slug })

      expect(response).to have_http_status(:ok)
      expect(email_field_value(response.body)).to eq("fiona@example.com")
    end

    it "does not prefill the email field when signed in as an organizer" do
      user = create(:user, email: "fiona@example.com")
      event = create(:event, public_reimbursement_page_enabled: true, organizers: [user])
      create_session(user, verified: true)

      get(:start, params: { event_name: event.slug })

      expect(response).to have_http_status(:ok)
      expect(email_field_value(response.body)).to be_blank
    end

    it "does not prefill the email field when signed out" do
      event = create(:event, public_reimbursement_page_enabled: true)

      get(:start, params: { event_name: event.slug })

      expect(response).to have_http_status(:ok)
      expect(email_field_value(response.body)).to be_blank
    end
  end

  describe "#create" do
    let(:event) { create(:event, public_reimbursement_page_enabled: true) }

    # A receipt with no user or receiptable, like an anonymous upload that was
    # later unpaired.
    def create_receipt(user:)
      receipt = Receipt.new(user:, upload_method: :receipt_center)
      receipt.file.attach(io: Rails.root.join("spec/fixtures/files/receipt.png").open, filename: "receipt.png", content_type: "image/png")
      receipt.save!(validate: user.present?)
      receipt
    end

    def create_report(email:, **params)
      post(:create, params: { reimbursement_report: { event_id: event.id, email:, report_name: "Snacks", **params } })
    end

    it "lets someone signed out start a report from the public page" do
      expect { create_report(email: "fiona@example.com") }.to change(Reimbursement::Report, :count).by(1)

      expect(response).to redirect_to(finished_reimbursement_reports_path(event))
      expect(event.reimbursement_reports.last.user.email).to eq("fiona@example.com")
    end

    it "doesn't let someone signed out claim an anonymous receipt" do
      receipt = create_receipt(user: nil)

      expect { create_report(email: "fiona@example.com", receipt_id: receipt.id, value: "10") }
        .not_to change(Reimbursement::Report, :count)

      expect(response).to redirect_to(root_path)
      expect(flash[:error]).to eq("You are not authorized to perform this action.")
      expect(receipt.reload.receiptable).to be_nil
    end

    it "lets a signed-in user start a report from a receipt in their Receipt Bin" do
      user = create(:user)
      receipt = create_receipt(user:)
      create_session(user, verified: true)

      create_report(email: user.email, receipt_id: receipt.id, value: "10")

      report = event.reimbursement_reports.last
      expect(response).to redirect_to(report)
      expect(receipt.reload.receiptable).to eq(report.expenses.sole)
    end

    it "doesn't let a signed-in user claim someone else's receipt" do
      user = create(:user)
      receipt = create_receipt(user: create(:user))
      create_session(user, verified: true)

      expect { create_report(email: user.email, receipt_id: receipt.id, value: "10") }
        .not_to change(Reimbursement::Report, :count)

      expect(response).to redirect_to(root_path)
      expect(receipt.reload.receiptable).to be_nil
    end
  end

  describe "#show" do
    render_views

    def header_badges(body)
      Nokogiri::HTML5(body).css("h3 .badge").map { |badge| badge.text.squish }
    end

    it "shows a single review requested badge naming the assigned reviewer" do
      creator = create(:user)
      event = create(:event)
      reviewer = create(:user, full_name: "Fiona Hackworth")
      create(:organizer_position, user: reviewer, event:)
      report = create(:reimbursement_report, user: creator, event:, reviewer:, aasm_state: :submitted)

      create_session(creator, verified: true)

      get(:show, params: { id: report.id })

      expect(response).to have_http_status(:ok)
      expect(header_badges(response.body)).to eq(["Review requested from Fiona H"])
    end

    it "shows an expense's category change in the timeline by label", versioning: true do
      event = create(:event)
      member = create(:user)
      create(:organizer_position, user: member, event:)
      report = create(:reimbursement_report, user: member, event:)
      expense = create(:reimbursement_expense, report:, memo: "Flights", transaction_category_slug: "travel")
      report.update!(aasm_state: "submitted")
      expense.update!(transaction_category_slug: "food-fun")
      create_session(member, verified: true)

      get(:show, params: { id: report.id })

      changes = Nokogiri::HTML5(response.body).css(".conversation_item li").map { |li| li.text.squish }
      expect(changes).to include("Category: Travel → Food / fun")
    end

    it "shows a change to the legacy category code in the timeline by its label", versioning: true do
      event = create(:event)
      member = create(:user)
      create(:organizer_position, user: member, event:)
      report = create(:reimbursement_report, user: member, event:)
      expense = create(:reimbursement_expense, report:, memo: "Flights", transaction_category_slug: "travel")
      report.update!(aasm_state: "submitted")
      # The enum is gone, so this is the change as PaperTrail recorded it while
      # the column was in use: the accounting codes, not their labels.
      expense.versions.create!(
        event: "update",
        whodunnit: member.id.to_s,
        object: { "reimbursement_report_id" => report.id, "expense_number" => expense.expense_number },
        object_changes: { "category" => [8110, 8130] }
      )
      create_session(member, verified: true)

      get(:show, params: { id: report.id })

      changes = Nokogiri::HTML5(response.body).css(".conversation_item li").map { |li| li.text.squish }
      expect(changes).to include("Category: Travel → Food & Entertainment")
    end

    it "asks submitters for a reviewer based on the organization's setting" do
      event = create(:event)
      member = create(:user)
      create(:organizer_position, user: member, event:, role: :member)
      report = create(:reimbursement_report, user: member, event:)
      create_session(member, verified: true)

      reviewer_selects = lambda do
        get(:show, params: { id: report.id })
        Nokogiri::HTML5(response.body).css('select[name="reviewer_id"]')
      end

      expect(reviewer_selects.call).to be_empty

      event.update!(reimbursement_reviewer_selection: :optional)
      selects = reviewer_selects.call
      expect(selects).not_to be_empty
      expect(selects.map { |select| select["required"] }).to all(be_nil)
      expect(selects.map { |select| select.at_css("option").text }).to all(eq("No preference"))

      event.update!(reimbursement_reviewer_selection: :required)
      selects = reviewer_selects.call
      expect(selects).not_to be_empty
      expect(selects.map { |select| select["required"] }).to all(eq("required"))
    end

    it "never asks card grant submitters for a reviewer" do
      event = create(:event, :card_grant_event, :with_positive_balance)
      member = create(:user)
      create(:organizer_position, user: member, event:, role: :member)
      card_grant = create(:card_grant, event:, user: member)
      report = create(:reimbursement_report, user: member, event:, card_grant:)
      create_session(member, verified: true)

      event.update!(reimbursement_reviewer_selection: :optional)
      get(:show, params: { id: report.id })
      body = Nokogiri::HTML5(response.body)
      expect(body.css('select[name="reviewer_id"]')).to be_empty
      expect(body.css('select[name="reimbursement_report[reviewer_id]"]')).not_to be_empty

      event.update!(reimbursement_reviewer_selection: :required)
      get(:show, params: { id: report.id })
      expect(Nokogiri::HTML5(response.body).css('select[name="reviewer_id"]')).to be_empty
    end

    it "shows the status badge when no reviewer is assigned" do
      creator = create(:user)
      event = create(:event)
      report = create(:reimbursement_report, user: creator, event:, aasm_state: :submitted)

      create_session(creator, verified: true)

      get(:show, params: { id: report.id })

      expect(response).to have_http_status(:ok)
      expect(header_badges(response.body)).to eq(["Review Requested"])
    end

    context "when the submitter's payout method is missing a date of birth" do
      let_it_be(:creator) { create(:user, full_name: "Fiona Hackworth") }
      let_it_be(:event) { create(:event) }
      let_it_be(:report) do
        payout_method = creator.personal_legal_entity.payout_methods.create!(default: true, details: create(:wise_transfer_payout_method_details))
        payout_method.details.update!(recipient_birthday: nil)
        create(:reimbursement_report, user: creator, event:, aasm_state: :reimbursement_requested, legal_entity_payout_method: payout_method, currency: "GBP").tap do |report|
          report.expenses.create!(value: 12.34, memo: "Stickers")
        end
      end

      it "asks the submitter to complete it, even while the method is locked" do
        create_session(creator, verified: true)

        get(:show, params: { id: report.id })

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("complete your payout information")

        # The form lives in the payout methods modal, which loads its frame when opened
        get(:payout_methods, params: { report_id: report.id })

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("payout_method_details[recipient_birthday]")
      end

      it "tells admins what the submitter needs to add instead of offering approval" do
        create_session(create(:user, :make_admin), verified: true)

        get(:show, params: { id: report.id })

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("add the recipient&#39;s date of birth to their payout method")
        expect(response.body).not_to include("Approve &amp; send Wise reimbursement")
      end

      it "offers admins an Edit button, since the method exists and only needs a field" do
        create_session(create(:user, :make_admin), verified: true)

        get(:show, params: { id: report.id })

        button = Nokogiri::HTML5(response.body).at_css("a[data-modal='edit_payout']")
        expect(button.text.squish).to start_with("Edit Fiona's payout information")
      end

      it "tells organizers they're waiting on the submitter" do
        manager = create(:user)
        create(:organizer_position, user: manager, event:, role: :manager)
        create_session(manager, verified: true)

        get(:show, params: { id: report.id })

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Waiting on Fiona")
      end
    end

    it "loads every expense's receipts without a query per expense" do
      creator = create(:user)
      report = create(:reimbursement_report, user: creator, event: create(:event))
      add_expense = lambda do
        expense = report.expenses.create!(value: 12.34, memo: "Lunch", transaction_category_slug: "food-fun")
        ::ReceiptService::Create.new(receiptable: expense, uploader: creator, attachments: [file_fixture("receipt.png")], upload_method: :receipts_page).run!
      end
      receipt_queries = lambda do
        count = 0
        counter = ->(*, payload) { count += 1 if payload[:sql].match?(/FROM "(receipts|active_storage_attachments|suggested_pairings)"/) && !payload[:cached] }
        ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { get(:show, params: { id: report.id }) }
        count
      end
      create_session(creator, verified: true)

      # The first render of a receipt generates its preview, which adds
      # queries of its own, so each count is taken on a second render.
      add_expense.call
      receipt_queries.call
      with_one = receipt_queries.call
      3.times { add_expense.call }
      receipt_queries.call
      with_four = receipt_queries.call

      expect(response).to have_http_status(:ok)
      expect(Nokogiri::HTML5(response.body).css("#expenses ul.receipts_list > div.receipt").size).to eq(4)
      expect(with_four).to eq(with_one)
    end

    it "shows a locked report's receipts without a delete button" do
      creator = create(:user)
      event = create(:event)
      report = create(:reimbursement_report, user: creator, event:)
      expense = report.expenses.create!(value: 12.34, memo: "Lunch", transaction_category_slug: "food-fun")
      receipt = ::ReceiptService::Create.new(receiptable: expense, uploader: creator, attachments: [file_fixture("receipt.png")], upload_method: :receipts_page).run!.first
      create_session(creator, verified: true)

      get(:show, params: { id: report.id })
      card = Nokogiri::HTML5(response.body).at_css("#receipts_for_#{expense.id} #receipt_#{receipt.id}")
      expect(card.at_css("[aria-label='Delete this receipt']")).to be_present

      report.update!(aasm_state: "submitted")

      get(:show, params: { id: report.id })
      card = Nokogiri::HTML5(response.body).at_css("#receipts_for_#{expense.id} #receipt_#{receipt.id}")
      expect(card).to be_present
      expect(card.at_css("[aria-label='Delete this receipt']")).to be_nil
    end
  end

  describe "#edit" do
    render_views

    context "when the report is backed by a card grant" do
      it "disables the organization picker and explains why" do
        admin = create(:user, :make_admin)
        event = create(:event)
        card_grant = create(:card_grant, event:, user: admin, sent_by: admin)
        report = create(:reimbursement_report, user: admin, event:, card_grant:)

        create_session(admin, verified: true)

        get(:edit, params: { id: report.id })
        picker = Nokogiri::HTML5(response.body).at_css(".combobox")

        expect(response).to have_http_status(:ok)
        expect(picker.at_css('input[role="combobox"]')["disabled"]).to be_present
        expect(picker["data-combobox-url-value"]).to be_nil
        expect(picker.at_css('input[type="hidden"][name="reimbursement_report[event_id]"]')["value"]).to eq(event.id.to_s)
        expect(response.body).to include("backed by a card grant")
      end
    end

    context "when the report is not backed by a card grant" do
      it "gives an admin a search picker rather than a list of every organization" do
        admin = create(:user, :make_admin)
        event = create(:event, name: "Current Org")
        create(:event, name: "Unrelated Org")
        report = create(:reimbursement_report, user: admin, event:)

        create_session(admin, verified: true)

        get(:edit, params: { id: report.id })
        page = Nokogiri::HTML5(response.body)
        picker = page.at_css(".combobox")

        expect(response).to have_http_status(:ok)
        expect(page.at_css('select[name="reimbursement_report[event_id]"]')).to be_nil
        expect(picker["data-combobox-url-value"]).to eq(event_search_admin_index_path)
        expect(picker["data-combobox-label-value"]).to eq("Current Org")
        expect(picker.at_css('input[type="hidden"][name="reimbursement_report[event_id]"]')["value"]).to eq(event.id.to_s)
        expect(response.body).not_to include("Unrelated Org")
        expect(response.body).not_to include("backed by a card grant")
      end

      it "lets a manager pick among their own organizations" do
        manager = create(:user)
        event = create(:event, name: "Current Org")
        other_event = create(:event, name: "Other Org")
        create(:event, name: "Unrelated Org")
        create(:organizer_position, user: manager, event:, role: :manager)
        create(:organizer_position, user: manager, event: other_event, role: :manager)
        report = create(:reimbursement_report, user: manager, event:)

        create_session(manager, verified: true)

        get(:edit, params: { id: report.id })
        picker = Nokogiri::HTML5(response.body).at_css(".combobox")

        expect(response).to have_http_status(:ok)
        expect(picker.at_css('input[role="combobox"]')["disabled"]).to be_nil
        expect(picker["data-combobox-url-value"]).to be_nil
        expect(JSON.parse(picker["data-combobox-choices-value"]).pluck("label")).to contain_exactly("Current Org", "Other Org")
        expect(picker["data-combobox-label-value"]).to eq("Current Org")
        expect(picker.at_css('input[type="hidden"][name="reimbursement_report[event_id]"]')["value"]).to eq(event.id.to_s)
      end

      it "shows a submitter who cannot move the report only its organization, disabled" do
        submitter = create(:user)
        event = create(:event, name: "Current Org")
        other_event = create(:event, name: "Other Org")
        create(:organizer_position, user: submitter, event:, role: :member)
        create(:organizer_position, user: submitter, event: other_event, role: :member)
        report = create(:reimbursement_report, user: submitter, event:)

        create_session(submitter, verified: true)

        get(:edit, params: { id: report.id })
        picker = Nokogiri::HTML5(response.body).at_css(".combobox")

        expect(response).to have_http_status(:ok)
        expect(picker.at_css('input[role="combobox"]')["disabled"]).to be_present
        expect(JSON.parse(picker["data-combobox-choices-value"]).pluck("label")).to eq(["Current Org"])
      end
    end

    context "when the report has no event" do
      it "renders with the user nav" do
        user = create(:user)
        report = create(:reimbursement_report, user:, event: nil)

        create_session(user, verified: true)

        get(:edit, params: { id: report.id })

        expect(response).to have_http_status(:ok)
      end
    end
  end

  describe "#update" do
    context "when event_id is changed to an event the user does not belong to" do
      it "blocks the event change and leaves the report on its original event" do
        attacker = create(:user)
        attacker_event = create(:event)
        create(:organizer_position, user: attacker, event: attacker_event)
        victim_event = create(:event)

        report = create(:reimbursement_report, user: attacker, event: attacker_event)
        # Pin the "open" state that ReportPolicy#update? (creator && open)
        # passes on. If the factory default ever stops producing an open
        # report, this regression test would silently become vacuous.
        expect(report.aasm_state).to eq("draft")

        create_session(attacker, verified: true)

        patch(:update, params: {
                id: report.id,
                reimbursement_report: { event_id: victim_event.id }
              })

        expect(flash[:error]).to match(/not authorized/i)
        expect(report.reload.event).to eq(attacker_event)
      end
    end

    context "when event_id is changed to an event the user manages" do
      it "allows the update" do
        user = create(:user)
        source_event = create(:event)
        create(:organizer_position, user:, event: source_event)
        destination_event = create(:event)
        create(:organizer_position, user:, event: destination_event)

        report = create(:reimbursement_report, user:, event: source_event)

        create_session(user, verified: true)

        patch(:update, params: {
                id: report.id,
                reimbursement_report: { event_id: destination_event.id }
              })

        expect(report.reload.event).to eq(destination_event)
      end
    end

    context "when event_id is changed to an event where the user is only a member (not manager)" do
      it "blocks the event change" do
        user = create(:user)
        source_event = create(:event)
        create(:organizer_position, user:, event: source_event)
        destination_event = create(:event)
        create(:organizer_position, user:, event: destination_event, role: :member)

        report = create(:reimbursement_report, user:, event: source_event)

        create_session(user, verified: true)

        patch(:update, params: {
                id: report.id,
                reimbursement_report: { event_id: destination_event.id }
              })

        expect(flash[:error]).to match(/not authorized/i)
        expect(report.reload.event).to eq(source_event)
      end
    end

    context "when the actor is an admin" do
      it "allows changing to any event" do
        admin = create(:user, :make_admin)
        source_event = create(:event)
        destination_event = create(:event)

        report = create(:reimbursement_report, user: admin, event: source_event)

        create_session(admin, verified: true)

        patch(:update, params: {
                id: report.id,
                reimbursement_report: { event_id: destination_event.id }
              })

        expect(flash[:error]).to be_blank
        expect(report.reload.event).to eq(destination_event)
      end
    end

    context "when event_id is not changed" do
      it "permits the creator to update other fields" do
        user = create(:user)
        event = create(:event)
        create(:organizer_position, user:, event:)
        report = create(:reimbursement_report, user:, event:, name: "Old Name")

        create_session(user, verified: true)

        patch(:update, params: {
                id: report.id,
                reimbursement_report: { report_name: "New Name" }
              })

        expect(report.reload.name).to eq("New Name")
        expect(report.event).to eq(event)
      end
    end

    context "when the report is backed by a card grant" do
      it "blocks changing the event even for admins" do
        admin = create(:user, :make_admin)
        source_event = create(:event)
        destination_event = create(:event)
        card_grant = create(:card_grant, event: source_event, user: admin, sent_by: admin)
        report = create(:reimbursement_report, user: admin, event: source_event, card_grant:)

        create_session(admin, verified: true)

        patch(:update, params: {
                id: report.id,
                reimbursement_report: { event_id: destination_event.id }
              })

        expect(flash[:error]).to match(/not authorized/i)
        expect(report.reload.event).to eq(source_event)
      end
    end

    context "when the report has no event yet" do
      # Reports created by email, SMS or Discord start without an event.
      # ReportPolicy#change_event? lets the creator place such a report on
      # an event, under the same rules as ReportPolicy#create?.

      it "lets the creator place it on an event they are a member of" do
        creator = create(:user)
        own_event = create(:event)
        create(:organizer_position, user: creator, event: own_event, role: :member)
        report = create(:reimbursement_report, user: creator, event: nil)

        create_session(creator, verified: true)

        patch(:update, params: {
                id: report.id,
                reimbursement_report: { event_id: own_event.id }
              })

        expect(flash[:success]).to be_present
        expect(report.reload.event).to eq(own_event)
      end

      it "lets the creator place it on an event whose public reimbursement page is enabled" do
        creator = create(:user)
        open_event = create(:event, public_reimbursement_page_enabled: true)
        report = create(:reimbursement_report, user: creator, event: nil)

        create_session(creator, verified: true)

        patch(:update, params: {
                id: report.id,
                reimbursement_report: { event_id: open_event.id }
              })

        expect(flash[:success]).to be_present
        expect(report.reload.event).to eq(open_event)
      end

      it "blocks placing it on an event the creator is not part of" do
        creator = create(:user)
        victim_event = create(:event, public_reimbursement_page_enabled: false)
        report = create(:reimbursement_report, user: creator, event: nil)

        create_session(creator, verified: true)

        patch(:update, params: {
                id: report.id,
                reimbursement_report: { event_id: victim_event.id }
              })

        expect(flash[:error]).to match(/not authorized/i)
        expect(report.reload.event).to be_nil
      end

      it "blocks placing it on a demo-mode event" do
        creator = create(:user)
        demo_event = create(:event, :demo_mode)
        report = create(:reimbursement_report, user: creator, event: nil)

        create_session(creator, verified: true)

        patch(:update, params: {
                id: report.id,
                reimbursement_report: { event_id: demo_event.id }
              })

        expect(flash[:error]).to match(/not authorized/i)
        expect(report.reload.event).to be_nil
      end

      it "blocks a nonexistent event id without raising" do
        creator = create(:user)
        report = create(:reimbursement_report, user: creator, event: nil)

        create_session(creator, verified: true)

        patch(:update, params: {
                id: report.id,
                reimbursement_report: { event_id: 999_999_999 }
              })

        expect(flash[:error]).to match(/not authorized/i)
        expect(report.reload.event).to be_nil
      end

      it "keeps a second event change manager-only" do
        creator = create(:user)
        own_event = create(:event)
        create(:organizer_position, user: creator, event: own_event, role: :member)
        other_event = create(:event)
        create(:organizer_position, user: creator, event: other_event, role: :member)
        report = create(:reimbursement_report, user: creator, event: nil)
        report.update!(event: own_event)

        create_session(creator, verified: true)

        patch(:update, params: {
                id: report.id,
                reimbursement_report: { event_id: other_event.id }
              })

        expect(flash[:error]).to match(/not authorized/i)
        expect(report.reload.event).to eq(own_event)
      end
    end

    context "reviewer_id assignment" do
      it "does not assign the reviewer when set by a non-manager creator" do
        creator = create(:user)
        event = create(:event)
        manager = create(:user)
        create(:organizer_position, user: manager, event:)
        report = create(:reimbursement_report, user: creator, event:)

        create_session(creator, verified: true)

        patch(:update, params: {
                id: report.id,
                reimbursement_report: { reviewer_id: manager.id }
              })

        expect(report.reload.reviewer_id).to be_nil
      end

      it "lets a card grant recipient assign a reviewer from the settings menu" do
        event = create(:event, :card_grant_event, :with_positive_balance)
        recipient = create(:user)
        reviewer = create(:user)
        create(:organizer_position, user: reviewer, event:)
        card_grant = create(:card_grant, event:, user: recipient)
        report = create(:reimbursement_report, user: recipient, event:, card_grant:)

        event.update!(reimbursement_reviewer_selection: :optional)
        create_session(recipient, verified: true)

        patch(:update, params: {
                id: report.id,
                reimbursement_report: { report_name: report.name, reviewer_id: reviewer.id }
              })

        expect(report.reload.reviewer_id).to eq(reviewer.id)
      end

      it "rejects an ineligible reviewer from a card grant recipient" do
        event = create(:event, :card_grant_event, :with_positive_balance)
        recipient = create(:user)
        outsider = create(:user)
        card_grant = create(:card_grant, event:, user: recipient)
        report = create(:reimbursement_report, user: recipient, event:, card_grant:)

        event.update!(reimbursement_reviewer_selection: :optional)
        create_session(recipient, verified: true)

        patch(:update, params: {
                id: report.id,
                reimbursement_report: { report_name: report.name, reviewer_id: outsider.id }
              })

        expect(response).to have_http_status(:unprocessable_content)
        expect(report.reload.reviewer_id).to be_nil
      end

      it "allows a manager to assign a reviewer on their own report" do
        manager = create(:user)
        event = create(:event)
        create(:organizer_position, user: manager, event:)
        other_manager = create(:user)
        create(:organizer_position, user: other_manager, event:)
        report = create(:reimbursement_report, user: manager, event:)

        create_session(manager, verified: true)

        patch(:update, params: {
                id: report.id,
                reimbursement_report: { reviewer_id: other_manager.id }
              })

        expect(report.reload.reviewer_id).to eq(other_manager.id)
      end

      it "allows a manager to assign a reviewer on someone else's report" do
        creator = create(:user)
        manager = create(:user)
        event = create(:event)
        create(:organizer_position, user: manager, event:)
        other_manager = create(:user)
        create(:organizer_position, user: other_manager, event:)
        report = create(:reimbursement_report, user: creator, event:)

        create_session(manager, verified: true)

        patch(:update, params: {
                id: report.id,
                reimbursement_report: { reviewer_id: other_manager.id }
              })

        expect(report.reload.reviewer_id).to eq(other_manager.id)
      end

      it "allows an admin to assign a reviewer" do
        admin = create(:user, :make_admin)
        event = create(:event)
        reviewer = create(:user)
        create(:organizer_position, user: reviewer, event:)
        report = create(:reimbursement_report, user: admin, event:)

        create_session(admin, verified: true)

        patch(:update, params: {
                id: report.id,
                reimbursement_report: { reviewer_id: reviewer.id }
              })

        expect(report.reload.reviewer_id).to eq(reviewer.id)
      end
    end
  end

  describe "#update_payout_method" do
    def ach(account: "12345678")
      LegalEntity::PayoutMethod::AchTransfer.new(account_number: account, routing_number: "021000021")
    end

    it "changes a draft report's payout method to one of the user's methods" do
      user = create(:user)
      default_pm = user.personal_legal_entity.payout_methods.create!(default: true, details: ach)
      other_pm = user.personal_legal_entity.payout_methods.create!(default: false, details: ach(account: "99999999"))
      report = create(:reimbursement_report, user:, event: create(:event), aasm_state: :draft)
      expect(report.legal_entity_payout_method).to eq(default_pm)

      create_session(user, verified: true)

      post(:update_payout_method, params: { report_id: report.id, legal_entity_payout_method_id: other_pm.id })

      expect(report.reload.legal_entity_payout_method).to eq(other_pm)
    end

    it "converts the report and its expenses when switching to a different-currency method" do
      stub_request(:get, /api\.column\.com\/institutions/)
        .to_return(status: 200, body: { country_code: "GB" }.to_json, headers: { "Content-Type" => "application/json" })

      user = create(:user)
      user.personal_legal_entity.payout_methods.create!(default: true, details: ach)
      wise = user.personal_legal_entity.payout_methods.create!(
        default: false,
        details: LegalEntity::PayoutMethod::WiseTransfer.new(
          address_line1: "1 Main St", address_city: "London", address_state: "England",
          address_postal_code: "SW1A 1AA", recipient_country: 1, currency: "GBP",
          recipient_birthday: "01/15/1990"
        )
      )
      report = create(:reimbursement_report, user:, event: create(:event), aasm_state: :draft)

      create_session(user, verified: true)

      post(:update_payout_method, params: { report_id: report.id, legal_entity_payout_method_id: wise.id })

      expect(report.reload.currency).to eq("GBP")
      expect(report.legal_entity_payout_method).to eq(wise)
    end

    it "refuses to assign a payout method belonging to another user" do
      user = create(:user)
      own_pm = user.personal_legal_entity.payout_methods.create!(default: true, details: ach)
      report = create(:reimbursement_report, user:, event: create(:event), aasm_state: :draft)

      stranger = create(:user)
      stranger_pm = stranger.personal_legal_entity.payout_methods.create!(default: true, details: ach)

      create_session(user, verified: true)

      post(:update_payout_method, params: { report_id: report.id, legal_entity_payout_method_id: stranger_pm.id })

      expect(flash[:error]).to eq("Payout method not found.")
      expect(report.reload.legal_entity_payout_method).to eq(own_pm)
    end

    it "refuses to assign an archived payout method" do
      user = create(:user)
      default_pm = user.personal_legal_entity.payout_methods.create!(default: true, details: ach)
      archived = user.personal_legal_entity.payout_methods.create!(default: false, archived: true, details: ach(account: "99999999"))
      report = create(:reimbursement_report, user:, event: create(:event), aasm_state: :draft)

      create_session(user, verified: true)

      post(:update_payout_method, params: { report_id: report.id, legal_entity_payout_method_id: archived.id })

      expect(flash[:error]).to eq("Payout method not found.")
      expect(report.reload.legal_entity_payout_method).to eq(default_pm)
    end

    it "is not authorized once the report is no longer a draft" do
      user = create(:user)
      default_pm = user.personal_legal_entity.payout_methods.create!(default: true, details: ach)
      other_pm = user.personal_legal_entity.payout_methods.create!(default: false, details: ach(account: "99999999"))
      report = create(:reimbursement_report, user:, event: create(:event), aasm_state: :submitted)

      create_session(user, verified: true)

      post(:update_payout_method, params: { report_id: report.id, legal_entity_payout_method_id: other_pm.id })

      expect(flash[:error]).to match(/not authorized/i)
      expect(report.reload.legal_entity_payout_method).to eq(default_pm)
    end
  end

  describe "#payout_methods" do
    render_views

    def ach
      LegalEntity::PayoutMethod::AchTransfer.new(account_number: "12345678", routing_number: "021000021")
    end

    it "keeps the payout methods out of the report page, behind a frame that loads when the modal opens" do
      user = create(:user)
      user.personal_legal_entity.payout_methods.create!(default: true, details: ach)
      report = create(:reimbursement_report, user:, event: create(:event))
      create_session(user, verified: true)

      get(:show, params: { id: report.id })

      frame = Nokogiri::HTML5(response.body).at_css("dialog#edit_payout turbo-frame#report_payout_methods")
      expect(frame["src"]).to eq(reimbursement_report_payout_methods_path(report))
      expect(frame["loading"]).to eq("lazy")
      expect(response.body).not_to include("payout-methods__rows")
    end

    it "renders the reimbursee's payout methods inside the frame" do
      user = create(:user)
      user.personal_legal_entity.payout_methods.create!(default: true, details: ach)
      report = create(:reimbursement_report, user:, event: create(:event))
      create_session(user, verified: true)

      get(:payout_methods, params: { report_id: report.id })

      expect(response).to have_http_status(:ok)
      frame = Nokogiri::HTML5(response.body).at_css("turbo-frame#report_payout_methods")
      expect(frame.at_css(".payout-methods__rows")).to be_present
      expect(frame.at_css("[data-modal='add_payout_method_modal']")).to be_present
    end

    it "shows neither the modal nor the methods to a manager who isn't the reimbursee" do
      user = create(:user)
      user.personal_legal_entity.payout_methods.create!(default: true, details: ach)
      manager = create(:user)
      event = create(:event)
      create(:organizer_position, user: manager, event:, role: :manager)
      report = create(:reimbursement_report, user:, event:)
      create_session(manager, verified: true)

      get(:show, params: { id: report.id })

      expect(response).to have_http_status(:ok)
      expect(Nokogiri::HTML5(response.body).at_css("dialog#edit_payout")).to be_nil

      get(:payout_methods, params: { report_id: report.id })

      expect(response).not_to have_http_status(:ok)
      expect(response.body).not_to include("payout-methods")
    end
  end

  describe "#update_currency" do
    it "converts the report and returns to it" do
      stub_request(:get, /api\.column\.com\/institutions/)
        .to_return(status: 200, body: { country_code: "GB" }.to_json, headers: { "Content-Type" => "application/json" })

      user = create(:user)
      wise = user.personal_legal_entity.payout_methods.create!(
        default: true,
        details: LegalEntity::PayoutMethod::WiseTransfer.new(
          address_line1: "1 Main St", address_city: "London", address_state: "England",
          address_postal_code: "SW1A 1AA", recipient_country: 1, currency: "GBP",
          recipient_birthday: "01/15/1990"
        )
      )
      report = create(:reimbursement_report, user:, event: create(:event))
      report.update_columns(currency: "USD", legal_entity_payout_method_id: wise.id)
      create_session(user, verified: true)

      post(:update_currency, params: { report_id: report.id })

      expect(response).to redirect_to(reimbursement_report_path(report))
      expect(report.reload.currency).to eq("GBP")
      expect(flash[:success]).to eq("Report updated to GBP.")
    end
  end

  describe "#submit" do
    it "lets submitters pick any manager, including ones who opted out of reviewing" do
      event = create(:event, reimbursement_reviewer_selection: :required)
      member = create(:user)
      other_member = create(:user)
      opted_out = create(:user)
      create(:organizer_position, user: member, event:, role: :member)
      create(:organizer_position, user: other_member, event:, role: :member)
      create(:organizer_position, user: opted_out, event:, role: :manager).reimbursement_reviewer_opt_ins.destroy_all
      report = create(:reimbursement_report, user: member, event:)

      create_session(member, verified: true)

      post(:submit, params: { report_id: report.id, reviewer_id: other_member.public_id })

      expect(flash[:error]).to eq("The selected reviewer is not eligible for this report.")
      expect(report.reload.reviewer).to be_nil

      post(:submit, params: { report_id: report.id, reviewer_id: opted_out.public_id })

      expect(flash[:error]).not_to eq("The selected reviewer is not eligible for this report.")
    end

    it "lets submitters skip picking a reviewer when it's optional" do
      event = create(:event, reimbursement_reviewer_selection: :optional)
      member = create(:user)
      create(:organizer_position, user: member, event:, role: :member)
      report = create(:reimbursement_report, user: member, event:)

      create_session(member, verified: true)

      post(:submit, params: { report_id: report.id, reviewer_id: "" })

      expect(response).to redirect_to(reimbursement_report_path(report))
    end

    it "does not raise for an eventless draft report" do
      user = create(:user)
      report = create(:reimbursement_report, user:, event: nil)

      create_session(user, verified: true)

      post(:submit, params: { report_id: report.id })

      expect(response).to redirect_to(reimbursement_report_path(report))
      expect(report.reload).to be_draft
    end

    it "posts the submitter's comment as a normal one, whatever the params say" do
      submitter = create(:user)
      submitter.personal_legal_entity.payout_methods.create!(default: true, details: LegalEntity::PayoutMethod::AchTransfer.new(account_number: "12345678", routing_number: "021000021"))
      report = create(:reimbursement_report, user: submitter, event: create(:event))
      expense = create(:reimbursement_expense, report:, value: 10.00, memo: "Stickers", transaction_category_slug: "project-supplies")
      ReceiptService::Create.new(
        receiptable: expense,
        uploader: submitter,
        attachments: [file_fixture("receipt.png")],
        upload_method: :receipts_page
      ).run!

      create_session(submitter, verified: true)

      post(:submit, params: { report_id: report.id, comment: { content: "Ready for review", admin_only: "1", action: "changes_requested" } })

      expect(report.reload).to be_submitted
      expect(report.comments.sole).to have_attributes(user: submitter, content: "Ready for review", admin_only: false, action: "commented")
    end
  end

  describe "#request_changes" do
    it "returns the report with a visible comment labeled as requesting changes, whatever the params say" do
      manager = create(:user)
      event = create(:event, organizers: [manager])
      report = create(:reimbursement_report, event:, aasm_state: :submitted)

      create_session(manager, verified: true)

      post(:request_changes, params: { report_id: report.id, comment: { content: "Please add a receipt", admin_only: "1", action: "rejected_transfer" } })

      expect(report.reload).to be_draft
      expect(report.comments.sole).to have_attributes(user: manager, content: "Please add a receipt", admin_only: false, action: "changes_requested")
    end
  end

  describe "#approve" do
    it "approves all pending expenses and requests reimbursement" do
      creator = create(:user)
      event = create(:event)
      approver = create(:user)
      create(:organizer_position, user: approver, event:)
      report = create(:reimbursement_report, user: creator, event:, aasm_state: :submitted, currency: "EUR")
      expense_one = create(:reimbursement_expense, report:, value: 10.00)
      expense_two = create(:reimbursement_expense, report:, value: 20.00)

      expect(report.team_review_required?).to be(true)
      expect(OrganizerPosition.where(user: creator, event:).exists?).to be(false)

      create_session(approver, verified: true)

      post(:approve, params: { report_id: report.id })

      expect(response).to redirect_to(reimbursement_report_path(report))
      expect(expense_one.reload.approved?).to be(true)
      expect(expense_one.approved_by_id).to eq(approver.id)
      expect(expense_two.reload.approved?).to be(true)
      expect(expense_two.approved_by_id).to eq(approver.id)
      expect(report.reload.aasm_state).to eq("reimbursement_requested")
      expect(flash[:success]).to eq("All expenses have been approved and the reimbursement has been requested; the HCB team will review the request promptly.")
    end

    it "rejects the report creator" do
      creator = create(:user)
      event = create(:event)
      report = create(:reimbursement_report, user: creator, event:, aasm_state: :submitted, currency: "EUR")
      create(:reimbursement_expense, report:, value: 10.00)

      create_session(creator, verified: true)

      post(:approve, params: { report_id: report.id })

      expect(flash[:error]).to match(/not authorized/i)
      expect(report.reload.aasm_state).to eq("submitted")
    end

    it "keeps approved expenses when the reimbursement guard fails" do
      creator = create(:user)
      event = create(:event)
      approver = create(:user)
      create(:organizer_position, user: approver, event:)
      report = create(:reimbursement_report, user: creator, event:, aasm_state: :submitted, currency: "USD")
      expense = create(:reimbursement_expense, report:, value: 10.00)

      create_session(approver, verified: true)

      post(:approve, params: { report_id: report.id })

      expect(expense.reload.approved?).to be(true)
      expect(report.reload.aasm_state).to eq("submitted")
      expect(flash[:error]).to be_present
    end
  end

  describe "paying out a report whose payout method is missing a date of birth" do
    let_it_be(:creator) { create(:user, full_name: "Fiona Hackworth") }
    let_it_be(:report) do
      payout_method = creator.personal_legal_entity.payout_methods.create!(default: true, details: create(:wise_transfer_payout_method_details))
      payout_method.details.update!(recipient_birthday: nil)
      create(:reimbursement_report, user: creator, event: create(:event), aasm_state: :reimbursement_requested, legal_entity_payout_method: payout_method, currency: "GBP").tap do |report|
        report.expenses.create!(value: 12.34, memo: "Stickers")
      end
    end
    let(:message) { "Fiona Hackworth needs to add the recipient's date of birth to their payout method before this report can be paid." }

    before do
      allow_any_instance_of(GovernanceService::Admin::Transfer::Approval).to receive(:ensure_may_approve!)
      create_session(create(:user, :make_admin), verified: true)
    end

    it "won't convert it to a Wise transfer" do
      expect {
        post(:convert_to_wise_transfer, params: { report_id: report.id })
      }.not_to change(WiseTransfer, :count)

      expect(response).to redirect_to(reimbursement_report_path(report))
      expect(flash[:error]).to eq(message)
    end

    it "won't approve it" do
      post(:admin_approve, params: { report_id: report.id, wise_total_without_fees: "15", wise_total_including_fees: "16" })

      expect(response).to redirect_to(reimbursement_report_path(report))
      expect(flash[:error]).to eq(message)
      expect(report.reload).to be_reimbursement_requested
    end

    it "won't send the Wise transfer" do
      expect(Reimbursement::PayoutHoldingService::ProcessSingle).not_to receive(:new)

      post(:admin_send_wise_transfer, params: { report_id: report.id })

      expect(response).to redirect_to(reimbursement_report_path(report))
      expect(flash[:error]).to eq(message)
    end
  end

  describe "#admin_approve for a Wise report" do
    let(:admin) { create(:user, :make_admin) }
    let(:report) do
      creator = create(:user)
      payout_method = creator.personal_legal_entity.payout_methods.create!(default: true, details: create(:wise_transfer_payout_method_details))
      event = create(:event, :with_positive_balance)
      create(:reimbursement_report, user: creator, event:, aasm_state: :reimbursement_requested, legal_entity_payout_method: payout_method, currency: "GBP").tap do |report|
        report.expenses.create!(value: 8.00, memo: "Stickers", aasm_state: :approved)
      end
    end

    before do
      create(:event, id: EventMappingEngine::EventIds::REIMBURSEMENT_CLEARING)
      create_session(admin, verified: true)
    end

    def approve(without_fees: "10.00", including_fees: "11.36")
      post(:admin_approve, params: { report_id: report.id, wise_total_without_fees: without_fees, wise_total_including_fees: including_fees })
    end

    it "counts the Wise total in cents against the admin's transfer limit" do
      limit = create(:governance_admin_transfer_limit, user: admin, amount_cents: 11_36)

      approve

      expect(flash[:error]).to be_nil
      expect(report.reload).to be_reimbursed
      attempt = limit.approval_attempts.sole
      expect(attempt).to be_approved
      expect(attempt.attempted_amount_cents).to eq(11_36)
      expect(attempt.attempted_amount_cents).to eq(report.payout_holding.amount_cents)
    end

    it "denies a Wise total one cent over the admin's transfer limit" do
      limit = create(:governance_admin_transfer_limit, user: admin, amount_cents: 11_35)

      approve

      expect(flash[:error]).to include("This transfer exceeds your limit of $11.35")
      expect(report.reload).to be_reimbursement_requested
      expect(limit.approval_attempts.sole).to be_denied_for_insufficient_limit
    end

    # As a float, 4.35 * 100 is 434.99999999999994.
    it "doesn't lose a cent when checking a Wise total against the report's maximum" do
      create(:governance_admin_transfer_limit, user: admin, amount_cents: 100_00)
      report.update!(maximum_amount_cents: 4_34)

      approve(without_fees: "4.00", including_fees: "4.35")

      expect(flash[:error]).to eq("This amount is above the maximum amount set by the organizers.")
      expect(report.reload).to be_reimbursement_requested
    end

    it "pays out exactly the Wise total" do
      create(:governance_admin_transfer_limit, user: admin, amount_cents: 100_00)

      approve(without_fees: "4.00", including_fees: "4.35")

      expect(flash[:error]).to be_nil
      expect(report.reload.conversion_rate).to eq(0.5)
      expect(report.expenses.find_by!(type: "Reimbursement::Expense::Fee").amount_cents).to eq(35)
      expect(report.payout_holding.amount_cents).to eq(4_35)
    end

    describe "when the approval is refused before the limit check" do
      let!(:limit) { create(:governance_admin_transfer_limit, user: admin, amount_cents: 100_000_00) }

      def expect_refusal(message)
        expect(flash[:error]).to eq(message)
        expect(report.reload).to be_reimbursement_requested
        expect(limit.approval_attempts).to be_empty
      end

      it "doesn't use the admin's limit if the total with fees is the smaller one" do
        approve(without_fees: "12.00", including_fees: "11.36")

        expect_refusal("The total including fees must be greater than or equal to the total without fees.")
      end

      it "doesn't use the admin's limit if the total is over $50,000" do
        approve(including_fees: "50000.01")

        expect_refusal("The total including fees must be less than $50,000.")
      end

      it "doesn't use the admin's limit if the organization can't afford it" do
        approve(including_fees: "49999.99")

        expect_refusal("This organization does not have sufficient funds to cover the transfer.")
      end

      it "doesn't use the admin's limit if the total is over the report's maximum" do
        report.update!(maximum_amount_cents: 11_35)

        approve

        expect_refusal("This amount is above the maximum amount set by the organizers.")
      end

      it "doesn't use the admin's limit if the payout method is incomplete" do
        report.payout_method.details.update!(recipient_birthday: nil)

        approve

        expect_refusal(report.incomplete_payout_method_message)
      end

      it "doesn't use the admin's limit if no expenses are approved" do
        report.expenses.update_all(aasm_state: "pending")

        approve

        expect(flash[:error]).to include("This report can't be approved.")
        expect(report.reload).to be_reimbursement_requested
        expect(limit.approval_attempts).to be_empty
      end

      it "doesn't use the admin's limit if the report is still with its organizers" do
        report.update_columns(aasm_state: "submitted")

        approve

        expect(flash[:error]).to include("This report can't be approved.")
        expect(report.reload).to be_submitted
        expect(limit.approval_attempts).to be_empty
      end
    end
  end

  describe "#admin_approve for a USD report" do
    let(:admin) { create(:user, :make_admin) }
    let(:report) do
      creator = create(:user)
      payout_method = creator.personal_legal_entity.payout_methods.create!(default: true, details: create(:ach_transfer_payout_method_details))
      event = create(:event, :with_positive_balance)
      create(:reimbursement_report, user: creator, event:, aasm_state: :reimbursement_requested, legal_entity_payout_method: payout_method, currency: "USD").tap do |report|
        report.expenses.create!(value: 10.00, memo: "Stickers", aasm_state: :approved)
      end
    end
    let!(:limit) { create(:governance_admin_transfer_limit, user: admin, amount_cents: 100_00) }

    before do
      create(:event, id: EventMappingEngine::EventIds::REIMBURSEMENT_CLEARING)
      create_session(admin, verified: true)
    end

    it "pays out the approved expenses and counts them against the admin's transfer limit" do
      post(:admin_approve, params: { report_id: report.id })

      expect(flash[:error]).to be_nil
      expect(report.reload).to be_reimbursed
      expect(report.payout_holding.amount_cents).to eq(10_00)
      expect(limit.approval_attempts.sole.attempted_amount_cents).to eq(10_00)
    end

    {
      "both Wise totals"                 => { wise_total_without_fees: "12.00", wise_total_including_fees: "13.00" },
      "blank Wise totals"                => { wise_total_without_fees: "", wise_total_including_fees: "" },
      "only the Wise total with fees"    => { wise_total_including_fees: "13.00" },
      "only the Wise total without fees" => { wise_total_without_fees: "12.00" },
    }.each do |description, totals|
      it "refuses #{description} without using the admin's limit" do
        post(:admin_approve, params: { report_id: report.id, **totals })

        expect(response).to redirect_to(reimbursement_report_path(report))
        expect(flash[:error]).to eq("This report is in USD, so it can't be approved with Wise totals.")
        expect(report.reload).to be_reimbursement_requested
        expect(report.conversion_rate).to eq(1.0)
        expect(report.expenses.where(type: "Reimbursement::Expense::Fee")).to be_empty
        expect(report.payout_holding).to be_nil
        expect(limit.approval_attempts).to be_empty
      end
    end
  end

  describe "#destroy" do
    it "lets an external contributor delete their own draft report" do
      user = create(:user)
      event = create(:event)
      report = create(:reimbursement_report, user:, event:, aasm_state: :draft)

      create_session(user, verified: true)

      delete(:destroy, params: { id: report.id })

      expect(Reimbursement::Report.find_by(id: report.id)).to be_nil
      expect(response).to redirect_to(my_reimbursements_path)
    end

    it "does not let an external contributor delete a report once it is submitted" do
      user = create(:user)
      report = create(:reimbursement_report, user:, event: create(:event), aasm_state: :submitted)

      create_session(user, verified: true)

      delete(:destroy, params: { id: report.id })

      expect(flash[:error]).to match(/not authorized/i)
      expect(report.reload).to be_present
    end

    it "does not let a stranger delete someone else's draft report" do
      report = create(:reimbursement_report, user: create(:user), event: create(:event), aasm_state: :draft)
      stranger = create(:user)

      create_session(stranger, verified: true)

      delete(:destroy, params: { id: report.id })

      expect(flash[:error]).to match(/not authorized/i)
      expect(report.reload).to be_present
    end
  end

  describe "#retry" do
    before do
      create(:event, :with_positive_balance, id: EventMappingEngine::EventIds::REIMBURSEMENT_CLEARING)
    end

    def failed_payout_holding_for(report)
      Reimbursement::PayoutHolding.create!(report:, amount_cents: 10_00, aasm_state: :settled).tap do |payout_holding|
        payout_holding.mark_sent!
        payout_holding.mark_failed!
      end
    end

    it "settles a failed payout so the nightly job re-creates it" do
      report = create(:reimbursement_report, aasm_state: :reimbursement_requested, currency: "USD")
      check = report.user.personal_legal_entity.payout_methods.create!(default: false, details: build(:check_payout_method_details))
      report.update_column(:legal_entity_payout_method_id, check.id)
      payout_holding = failed_payout_holding_for(report)
      admin = create(:user, :make_admin)

      create_session(admin, verified: true)

      post(:retry, params: { report_id: report.id })

      expect(payout_holding.reload).to be_settled
      expect(response).to redirect_to(report)
    end

    it "does not let a non-admin retry a failed payout" do
      report = create(:reimbursement_report, aasm_state: :reimbursement_requested)
      payout_holding = failed_payout_holding_for(report)

      create_session(report.user, verified: true)

      post(:retry, params: { report_id: report.id })

      expect(payout_holding.reload).to be_failed
      expect(flash[:error]).to match(/not authorized/i)
    end

    it "refuses to retry a payout that has not failed" do
      report = create(:reimbursement_report, aasm_state: :reimbursement_requested)
      payout_holding = Reimbursement::PayoutHolding.create!(report:, amount_cents: 10_00, aasm_state: :settled)
      admin = create(:user, :make_admin)

      create_session(admin, verified: true)

      post(:retry, params: { report_id: report.id })

      expect(payout_holding.reload).to be_settled
      expect(flash[:error]).to match(/failed payouts/i)
    end

    it "refuses to retry a payout whose report has no payout method" do
      admin = create(:user, :make_admin)
      report = create(:reimbursement_report, aasm_state: :reimbursement_requested, user: admin, event: create(:event))
      allow(report).to receive(:payout_method).and_return(nil)
      allow(Reimbursement::Report).to receive(:find).and_return(report)
      payout_holding = failed_payout_holding_for(report)

      create_session(admin, verified: true)

      post(:retry, params: { report_id: report.id })

      expect(payout_holding.reload).to be_failed
      expect(flash[:error]).to match(/no payout method on file/i)
    end

    it "refuses to retry a payout whose payout method is unsupported" do
      admin = create(:user, :make_admin)
      report = create(:reimbursement_report, aasm_state: :reimbursement_requested, user: admin, event: create(:event), currency: "USD")
      check = admin.personal_legal_entity.payout_methods.create!(default: false, details: build(:check_payout_method_details))
      report.update_column(:legal_entity_payout_method_id, check.id)
      payout_method = report.payout_method
      allow(report).to receive(:payout_method).and_return(payout_method)
      allow(payout_method).to receive(:unsupported?).and_return(true)
      allow(Reimbursement::Report).to receive(:find).and_return(report)
      payout_holding = failed_payout_holding_for(report)

      create_session(admin, verified: true)

      post(:retry, params: { report_id: report.id })

      expect(payout_holding.reload).to be_failed
      expect(flash[:error]).to match(/unsupported/i)
    end

    it "refuses to retry a wise payout" do
      report = create(:reimbursement_report, aasm_state: :reimbursement_requested, currency: "GBP")
      wise = report.user.personal_legal_entity.payout_methods.create!(default: false, details: build(:wise_transfer_payout_method_details))
      report.update_column(:legal_entity_payout_method_id, wise.id)
      payout_holding = failed_payout_holding_for(report)
      admin = create(:user, :make_admin)

      create_session(admin, verified: true)

      post(:retry, params: { report_id: report.id })

      expect(payout_holding.reload).to be_failed
      expect(flash[:error]).to match(/wise/i)
    end

    it "refuses to retry a payout whose payout method was removed" do
      report = create(:reimbursement_report, aasm_state: :reimbursement_requested, currency: "USD")
      check = report.user.personal_legal_entity.payout_methods.create!(default: false, details: build(:check_payout_method_details))
      report.update_column(:legal_entity_payout_method_id, check.id)
      payout_holding = failed_payout_holding_for(report)
      check.archive!
      admin = create(:user, :make_admin)

      create_session(admin, verified: true)

      post(:retry, params: { report_id: report.id })

      expect(payout_holding.reload).to be_failed
      expect(flash[:error]).to match(/removed/i)
    end

    it "settles a failed ACH payout" do
      report = create(:reimbursement_report, aasm_state: :reimbursement_requested, currency: "USD")
      ach = report.user.personal_legal_entity.payout_methods.create!(default: false, details: build(:ach_transfer_payout_method_details))
      report.update_column(:legal_entity_payout_method_id, ach.id)
      payout_holding = failed_payout_holding_for(report)
      admin = create(:user, :make_admin)

      create_session(admin, verified: true)

      post(:retry, params: { report_id: report.id })

      expect(payout_holding.reload).to be_settled
      expect(flash[:success]).to match(/nightly/i)
    end

    it "does not raise when the holding stops being failed before the lock is taken" do
      report = create(:reimbursement_report, aasm_state: :reimbursement_requested, currency: "USD")
      check = report.user.personal_legal_entity.payout_methods.create!(default: false, details: build(:check_payout_method_details))
      report.update_column(:legal_entity_payout_method_id, check.id)
      payout_holding = failed_payout_holding_for(report)
      allow(Reimbursement::Report).to receive(:find).and_return(report)
      # The user resaves their payout settings (which settles failed holdings)
      # between the controller loading the holding and locking it.
      allow(payout_holding).to receive(:lock!).and_wrap_original do |lock, *args|
        Reimbursement::PayoutHolding.find(payout_holding.id).mark_settled!
        lock.call(*args)
      end
      admin = create(:user, :make_admin)

      create_session(admin, verified: true)

      post(:retry, params: { report_id: report.id })

      expect(payout_holding.reload).to be_settled
      expect(flash[:error]).to match(/failed payouts/i)
    end
  end

  describe "#show" do
    render_views

    context "when the viewer is an auditor" do
      it "renders the event's mission statement" do
        admin = create(:user, :make_admin)
        event = create(:event, description: "Audit-target mission statement")
        report = create(:reimbursement_report, user: admin, event:)

        create_session(admin, verified: true)

        get(:show, params: { id: report.id })

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Audit-target mission statement")
      end

      it "renders without error for a draft report with no event" do
        admin = create(:user, :make_admin)
        user = create(:user)
        report = create(:reimbursement_report, user:, event: nil)

        create_session(admin, verified: true)

        get(:show, params: { id: report.id })

        expect(response).to have_http_status(:ok)
        expect(response.body).not_to include("Mission statement")
      end
    end

    context "when the viewer is a report creator who is not an auditor" do
      it "does not render the mission statement" do
        user = create(:user)
        event = create(:event, description: "Non-auditor mission statement")
        report = create(:reimbursement_report, user:, event:)

        create_session(user, verified: true)

        get(:show, params: { id: report.id })

        expect(response).to have_http_status(:ok)
        expect(response.body).not_to include("Mission statement")
        expect(response.body).not_to include("Non-auditor mission statement")
      end
    end

    context "when the viewer is the creator of a report with no event" do
      it "renders the edit icon and leaves the organization picker enabled" do
        creator = create(:user)
        report = create(:reimbursement_report, user: creator, event: nil)

        create_session(creator, verified: true)

        get(:show, params: { id: report.id })
        picker = Nokogiri::HTML5(response.body).at_css("dialog#edit .combobox")

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Edit this report&#39;s properties.")
        expect(picker.at_css('input[role="combobox"]')["disabled"]).to be_nil
        expect(picker.at_css('input[role="combobox"]')["required"]).to be_nil
      end
    end

    context "when the report is closed" do
      def form_controls
        Nokogiri::HTML5(response.body).css("dialog#edit input[name^='reimbursement_report'], dialog#edit select")
      end

      let_it_be(:event) { create(:event, :card_grant_event, :with_positive_balance) }
      let_it_be(:manager) { create(:user) }
      let(:report) { create(:reimbursement_report, user: create(:user), event:, aasm_state: :reimbursed, reviewer: manager, maximum_amount_cents: 500_00) }

      before do
        create(:event, :with_positive_balance, id: EventMappingEngine::EventIds::REIMBURSEMENT_CLEARING)
        create(:organizer_position, user: manager, event:, role: :manager)
        Reimbursement::PayoutHolding.create!(report:, amount_cents: 10_00, aasm_state: :sent)
      end

      it "shows the settings to a manager with every field disabled and no way to save" do
        create_session(manager, verified: true)

        get(:show, params: { id: report.id })

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("View this report&#39;s properties.")
        expect(response.body).to include("Report settings")
        expect(form_controls.map { |control| control["name"] }).to contain_exactly(
          "reimbursement_report[report_name]",
          "reimbursement_report[report_to]",
          "reimbursement_report[maximum_amount]",
          "reimbursement_report[event_id]",
          "reimbursement_report[reviewer_id]"
        )
        expect(form_controls).to all(satisfy("be disabled") { |control| control.has_attribute?("disabled") })
        expect(response.body).not_to include("Update report")
        selected = Nokogiri::HTML5(response.body).css("select[name='reimbursement_report[reviewer_id]'] option[selected]")
        expect(selected.map { |option| option["value"].to_i }).to eq([manager.id])
      end

      it "lets the creator, who is not an organizer, view the settings too" do
        create_session(report.user, verified: true)

        get(:show, params: { id: report.id })

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("View this report&#39;s properties.")
        expect(form_controls).to all(satisfy("be disabled") { |control| control.has_attribute?("disabled") })
        expect(response.body).not_to include("Update report")
        expect(response.body).not_to include("Delete report")
      end
    end

    context "when expenses were edited after the report was submitted", versioning: true do
      it "shows the expense edits and removals in the timeline, but not edits made while drafting or removed fees" do
        admin = create(:user, :make_admin, full_name: "Ops Person")
        report = create(:reimbursement_report, currency: "EUR")
        expense = create(:reimbursement_expense, report:, memo: "Draft memo", value: 10)
        expense.update!(memo: "Train ticket")
        hotel = create(:reimbursement_expense, report:, memo: "Hotel", value: 40)
        fee = create(:reimbursement_expense, report:, memo: "Wise transfer fee", type: Reimbursement::Expense::Fee.name)
        report.update!(aasm_state: :submitted)

        PaperTrail.request(whodunnit: admin.id) { expense.update!(value: 7.5, memo: "Train ticket (capped)") }
        PaperTrail.request(whodunnit: report.user.id) { hotel.destroy }
        fee.destroy

        create_session(admin, verified: true)
        get(:show, params: { id: report.id })

        expect(response).to have_http_status(:ok)
        timeline = Nokogiri::HTML5(response.body).css(".comments .conversation_item").map { |item| item.text.squish }
        edit = timeline.find { |text| text.include?("edited expense ##{expense.expense_number}") }

        expect(edit).to include("Ops P")
        expect(edit).to include("Amount: €10.00 → €7.50")
        expect(edit).to include("Memo: Train ticket → Train ticket (capped)")
        removal = timeline.find { |text| text.include?("removed expense ##{hotel.expense_number}") }

        expect(removal).to include("Memo: Hotel")
        expect(removal).to include("Amount: €40.00")
        expect(timeline.join).not_to include("Draft memo")
        expect(timeline.join).not_to include("Wise transfer fee")
      end

      it "keeps the history of an expense that was later deleted, marked as deleted and without a link" do
        admin = create(:user, :make_admin)
        report = create(:reimbursement_report)
        report.update!(aasm_state: :submitted)
        expense = create(:reimbursement_expense, report:, memo: "Hotel", value: 80)
        expense.update!(memo: "Hostel")
        expense.destroy

        create_session(admin, verified: true)
        get(:show, params: { id: report.id })

        expect(response).to have_http_status(:ok)
        timeline = Nokogiri::HTML5(response.body).css(".comments .conversation_item")
        edit = timeline.find { |item| item.text.squish.include?("edited expense ##{expense.expense_number}") }

        expect(edit.text.squish).to include("edited expense ##{expense.expense_number} (deleted)")
        expect(edit.text.squish).to include("Memo: Hotel → Hostel")
        expect(edit.css("a[href='##{expense.expense_number}']")).to be_empty
        expect(timeline.map { |item| item.text.squish }).to include(a_string_matching(/removed expense ##{expense.expense_number}/))
      end
    end

  end

  describe "#update maximum amount and reviewer" do
    let_it_be(:event) { create(:event, :card_grant_event, :with_positive_balance) }
    let_it_be(:reviewer) { create(:user).tap { |user| create(:organizer_position, user:, event:, role: :manager) } }

    def submit_maximum_amount_and_reviewer(actor, report)
      create_session(actor, verified: true)

      patch(:update, params: {
              id: report.id,
              reimbursement_report: { report_name: "Renamed", maximum_amount: "250.00", reviewer_id: reviewer.id }
            })

      report.reload
    end

    def card_grant_report(recipient, aasm_state: :draft)
      event.update!(reimbursement_reviewer_selection: :optional)
      card_grant = create(:card_grant, event:, user: recipient)
      create(:reimbursement_report, user: recipient, event:, card_grant:, aasm_state:)
    end

    it "saves both for an admin" do
      report = create(:reimbursement_report, user: create(:user), event:)

      report = submit_maximum_amount_and_reviewer(create(:user, :make_admin), report)

      expect(report.maximum_amount_cents).to eq(250_00)
      expect(report.reviewer_id).to eq(reviewer.id)
    end

    it "saves both for a manager" do
      manager = create(:user)
      create(:organizer_position, user: manager, event:, role: :manager)
      report = create(:reimbursement_report, user: create(:user), event:, aasm_state: :submitted)

      report = submit_maximum_amount_and_reviewer(manager, report)

      expect(report.maximum_amount_cents).to eq(250_00)
      expect(report.reviewer_id).to eq(reviewer.id)
    end

    it "saves both for a manager of the parent organization" do
      parent_manager = create(:user)
      event.update!(parent: create(:event))
      create(:organizer_position, user: parent_manager, event: event.parent, role: :manager)
      report = create(:reimbursement_report, user: create(:user), event:)

      report = submit_maximum_amount_and_reviewer(parent_manager, report)

      expect(report.maximum_amount_cents).to eq(250_00)
      expect(report.reviewer_id).to eq(reviewer.id)
    end

    it "saves only the reviewer for a manager once reimbursement is requested" do
      manager = create(:user)
      create(:organizer_position, user: manager, event:, role: :manager)
      report = create(:reimbursement_report, user: create(:user), event:, aasm_state: :reimbursement_requested)

      report = submit_maximum_amount_and_reviewer(manager, report)

      expect(report.maximum_amount_cents).to be_nil
      expect(report.reviewer_id).to eq(reviewer.id)
    end

    it "saves neither for a member editing their own draft" do
      member = create(:user)
      create(:organizer_position, user: member, event:, role: :member)
      report = create(:reimbursement_report, user: member, event:)

      report = submit_maximum_amount_and_reviewer(member, report)

      expect(report.name).to eq("Renamed")
      expect(report.maximum_amount_cents).to be_nil
      expect(report.reviewer_id).to be_nil
    end

    it "saves neither for a reader editing their own draft" do
      reader = create(:user)
      create(:organizer_position, user: reader, event:, role: :reader)
      report = create(:reimbursement_report, user: reader, event:)

      report = submit_maximum_amount_and_reviewer(reader, report)

      expect(report.name).to eq("Renamed")
      expect(report.maximum_amount_cents).to be_nil
      expect(report.reviewer_id).to be_nil
    end

    it "saves neither for an outside contributor editing their own draft" do
      contributor = create(:user)
      report = create(:reimbursement_report, user: contributor, event:)

      report = submit_maximum_amount_and_reviewer(contributor, report)

      expect(report.name).to eq("Renamed")
      expect(report.maximum_amount_cents).to be_nil
      expect(report.reviewer_id).to be_nil
    end

    it "saves only the reviewer for a card grant recipient editing their own draft" do
      recipient = create(:user)
      create(:organizer_position, user: recipient, event:, role: :member)
      report = card_grant_report(recipient)

      report = submit_maximum_amount_and_reviewer(recipient, report)

      expect(report.maximum_amount_cents).to be_nil
      expect(report.reviewer_id).to eq(reviewer.id)
    end

    it "saves neither for a card grant recipient once reimbursement is requested" do
      recipient = create(:user)
      report = card_grant_report(recipient, aasm_state: :reimbursement_requested)

      report = submit_maximum_amount_and_reviewer(recipient, report)

      expect(report.name).to eq("Renamed")
      expect(report.maximum_amount_cents).to be_nil
      expect(report.reviewer_id).to be_nil
    end

    {
      "an auditor"  => ->(_event) { create(:user, :make_auditor) },
      "a member"    => ->(event) { create(:user).tap { |user| create(:organizer_position, user:, event:, role: :member) } },
      "an outsider" => ->(_event) { create(:user) },
    }.each do |actor_description, build_actor|
      it "does not let #{actor_description} update someone else's report" do
        report = create(:reimbursement_report, user: create(:user), event:)

        report = submit_maximum_amount_and_reviewer(instance_exec(event, &build_actor), report)

        expect(flash[:error]).to match(/not authorized/i)
        expect(report.name).not_to eq("Renamed")
        expect(report.maximum_amount_cents).to be_nil
        expect(report.reviewer_id).to be_nil
      end
    end
  end

  describe "maximum amount and reviewer fields on the edit form" do
    render_views

    let_it_be(:event) { create(:event, :card_grant_event, :with_positive_balance) }

    def maximum_amount_field?
      Nokogiri::HTML5(response.body).at_css("input[name='reimbursement_report[maximum_amount]']").present?
    end

    def reviewer_options
      Nokogiri::HTML5(response.body).css("select[name='reimbursement_report[reviewer_id]'] option").map { |option| [option.text, option["value"]] }
    end

    def reviewer_option_ids
      reviewer_options.map(&:last).compact_blank.map(&:to_i)
    end

    it "hides both from a member editing their own draft" do
      member = create(:user)
      create(:organizer_position, user: member, event:, role: :member)
      report = create(:reimbursement_report, user: member, event:)
      create_session(member, verified: true)

      get(:edit, params: { id: report.id })

      expect(response).to have_http_status(:ok)
      expect(maximum_amount_field?).to eq(false)
      expect(reviewer_options).to be_empty
    end

    it "hides both from an auditor viewing the report" do
      report = create(:reimbursement_report, user: create(:user), event:)
      create_session(create(:user, :make_auditor), verified: true)

      get(:show, params: { id: report.id })

      expect(response).to have_http_status(:ok)
      expect(maximum_amount_field?).to eq(false)
      expect(reviewer_options).to be_empty
    end

    it "shows both to a manager, offering every eligible reviewer" do
      manager = create(:user)
      create(:organizer_position, user: manager, event:, role: :manager)
      event.update!(parent: create(:event))
      parent_manager = create(:user)
      create(:organizer_position, user: parent_manager, event: event.parent, role: :manager)
      create(:organizer_position, user: create(:user), event:, role: :member)
      report = create(:reimbursement_report, user: create(:user), event:)
      create_session(manager, verified: true)

      get(:edit, params: { id: report.id })

      expect(response).to have_http_status(:ok)
      expect(maximum_amount_field?).to eq(true)
      expect(reviewer_options.first).to eq(["Anyone", ""])
      expect(reviewer_option_ids).to contain_exactly(manager.id, parent_manager.id)
    end

    it "shows both to an admin" do
      reviewer = create(:user)
      create(:organizer_position, user: reviewer, event:, role: :manager)
      report = create(:reimbursement_report, user: create(:user), event:)
      create_session(create(:user, :make_admin), verified: true)

      get(:edit, params: { id: report.id })

      expect(response).to have_http_status(:ok)
      expect(maximum_amount_field?).to eq(true)
      expect(reviewer_option_ids).to contain_exactly(reviewer.id)
    end

    it "shows a card grant recipient who is also a member only the reviewer field, with the eligible reviewers" do
      recipient = create(:user)
      create(:organizer_position, user: recipient, event:, role: :member)
      reviewer = create(:user)
      create(:organizer_position, user: reviewer, event:, role: :manager)
      event.update!(reimbursement_reviewer_selection: :optional)
      card_grant = create(:card_grant, event:, user: recipient)
      report = create(:reimbursement_report, user: recipient, event:, card_grant:)
      create_session(recipient, verified: true)

      get(:edit, params: { id: report.id })

      expect(response).to have_http_status(:ok)
      expect(maximum_amount_field?).to eq(false)
      expect(reviewer_options.first).to eq(["No preference", ""])
      expect(reviewer_option_ids).to contain_exactly(reviewer.id)
    end
  end
end
