# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin PostHog privacy masking", type: :request do
  let(:admin) { create(:user, :make_admin) }

  before do
    admin_session = create(:user_session, user: admin, verified: true, expiration_at: 1.hour.from_now)

    allow_any_instance_of(SessionsHelper)
      .to receive(:find_current_session)
      .and_return(admin_session)
  end

  def doc
    Nokogiri::HTML5(response.body)
  end

  # Every element showing `value` in its own text or in an attribute (an input's
  # value, a copy button's data-clipboard-text-value) that no class keeps out of
  # session replay.
  def unmasked(value)
    showing = doc.css("body, body *").select do |element|
      own_text = element.children.select(&:text?).map(&:text).join
      own_text.include?(value) || element.attribute_nodes.any? { |attribute| attribute.value.include?(value) }
    end
    raise ArgumentError, "#{value} isn't on the page" if showing.empty?

    showing.reject { |element| excluded?(element) || element.matches?(".ph-mask, .ph-mask *") }
  end

  def excluded?(element) = element.matches?(".ph-no-capture, .ph-no-capture *")

  def with_sidebar_layout(enabled)
    enabled ? Flipper.enable(Admin::SidebarLayout::FLAG, admin) : Flipper.disable(Admin::SidebarLayout::FLAG)
  end

  describe "layout masking" do
    it "masks the content area, flash, tooltips, and shared popover on the sidebar layout while keeping sidebar nav unmasked" do
      with_sidebar_layout(true)

      get users_admin_index_path

      expect(response).to have_http_status(:ok)
      expect(doc.at_css("article.admin-app__content.ph-mask #main")).to be_present
      expect(doc.at_css("#tooltip-container.ph-mask")).to be_present
      expect(doc.at_css("#flash-container.ph-mask")).to be_present
      expect(doc.at_css("#shared_popover.ph-mask")).to be_present
      expect(doc.at_css("aside#sidebar")["class"]).not_to include("ph-mask")
      expect(doc.at_css("aside#sidebar").ancestors(".ph-mask, .ph-no-capture")).to be_empty
    end

    it "masks main content, flash, and tooltips on the legacy admin layout" do
      with_sidebar_layout(false)

      get users_admin_index_path

      expect(response).to have_http_status(:ok)
      expect(doc.at_css("#main.ph-mask")).to be_present
      expect(doc.at_css("#tooltip-container.ph-mask")).to be_present
      expect(doc.at_css("#flash-container.ph-mask")).to be_present
    end
  end

  describe "sensitive admin pages" do
    [true, false].each do |sidebar|
      context "with sidebar layout #{sidebar ? "on" : "off"}" do
        before { with_sidebar_layout(sidebar) }

        it "excludes email and phone cells on /admin/users" do
          target = create(:user, full_name: "Ada Lovelace", email: "ada@example.com", phone_number: "+14155550100")

          get users_admin_index_path, params: { q: target.email }

          expect(response).to have_http_status(:ok)
          excluded_text = doc.css("td.ph-no-capture").map(&:text).join(" ")
          expect(excluded_text).to include("ada@example.com")
          expect(excluded_text).to include("14155550100")
        end

        it "excludes account and routing numbers on /admin/account_numbers" do
          event = create(:event)
          allow_any_instance_of(Column::AccountNumber).to receive(:create_column_account_number)
          Column::AccountNumber.create!(
            event:,
            account_number: "987654321098",
            routing_number: "121145433",
            column_id: "acno_test_1",
            deposit_only: false
          )

          get account_numbers_admin_index_path

          expect(response).to have_http_status(:ok)
          excluded_cells = doc.css("td.ph-no-capture").map { |td| td.text.strip }
          expect(excluded_cells).to include("987654321098", "121145433")
        end

        it "excludes the Tax1099 import tool" do
          get new_admin_tax1099_import_path

          expect(response).to have_http_status(:ok)
          expect(doc.at_css("[data-controller='tax1099-import'].ph-no-capture")).to be_present
        end

        it "excludes W9 list rows and upload form" do
          get admin_w9s_path
          expect(response).to have_http_status(:ok)
          expect(doc.at_css("tbody.ph-no-capture")).to be_present

          get new_admin_w9_path
          expect(response).to have_http_status(:ok)
          expect(doc.at_css("form.ph-no-capture")).to be_present
        end

        it "excludes tax forms and legal entities tables" do
          get admin_tax_forms_path
          expect(response).to have_http_status(:ok)
          expect(doc.at_css("tbody.ph-no-capture")).to be_present

          get admin_legal_entities_path
          expect(response).to have_http_status(:ok)
          expect(doc.at_css("tbody.ph-no-capture")).to be_present
        end

        it "excludes payee, address, email, and bank details on wire review" do
          event = create(:event, :with_positive_balance)
          wire = Wire.new(
            event:,
            user: admin,
            amount_cents: 5_500,
            currency: "USD",
            recipient_name: "Grace Hopper",
            recipient_email: "grace@example.com",
            payment_for: "Travel",
            bic_code: "HIBKUS44",
            account_number: "111122223333",
            memo: "Travel",
            address_line1: "42 Main St",
            address_city: "Burlington",
            address_state: "VT",
            address_postal_code: "05401",
            recipient_country: "US",
            legal_id: "NATIONAL-ID-99",
            local_account_number: "LOCAL-ACCT-77"
          )
          wire.run_callbacks(:validation) { true }
          wire.save!(validate: false)

          get wire_process_admin_path(wire)

          expect(response).to have_http_status(:ok)
          excluded_text = doc.css(".ph-no-capture").map(&:text).join(" ")
          expect(excluded_text).to include("Grace Hopper", "grace@example.com", "HIBKUS44", "111122223333", "42 Main St", "NATIONAL-ID-99", "LOCAL-ACCT-77")
        end

        it "excludes email body iframe and omits email subject from <title>" do
          recipient = create(:user, email: "secret-recipient@example.com")
          message = Ahoy::Message.create!(
            user: recipient,
            to: recipient.email,
            subject: "Your private login code 123456",
            sent_at: 1.minute.ago
          )

          get url_for(controller: "admin", action: "email", message_id: message.id)

          expect(response).to have_http_status(:ok)
          expect(doc.at_css("iframe.ph-no-capture")).to be_present
          expect(doc.at_css("title")&.text.to_s).not_to include("Your private login code 123456")
        end

        it "masks user admin page, excludes email/record inspector, and omits user name from <title>" do
          target = create(:user, full_name: "Katherine Johnson", email: "katherine@example.com")

          get admin_user_path(target)

          expect(response).to have_http_status(:ok)
          expect(doc.at_css("title").text).not_to include("Katherine Johnson")
          excluded_text = doc.css(".ph-no-capture").map(&:text).join(" ")
          expect(excluded_text).to include("katherine@example.com")

          if sidebar
            expect(doc.at_css("#main h2").text.squish).to eq("Katherine Johnson")
            expect(doc.at_css("details.ph-no-capture")).to be_present
          else
            expect(doc.at_css("turbo-frame#settings.ph-mask")).to be_present
            expect(doc.at_css(".admin-tools.ph-no-capture")).to be_present
          end
        end
      end
    end
  end

  describe "bank details on a reimbursement report" do
    before { allow(ColumnService).to receive(:get).with(/\A\/institutions\//).and_return({ "country_code" => "GB" }) }

    def report_paid_by(details)
      user = create(:user)
      payout_method = user.personal_legal_entity.payout_methods.create!(default: true, details:)
      report = create(:reimbursement_report, user:, event: create(:event))
      report.update_columns(currency: details.currency, legal_entity_payout_method_id: payout_method.id)
      report
    end

    let(:wise_details) do
      build(:wise_transfer_payout_method_details, account_holder: "Ada L. Holder", bank_name: "Bank of Ada", account_number: "WISE-ACCT-4455")
    end

    it "keeps ACH numbers and the payout method picker's last four out of replay" do
      report = report_paid_by(build(:ach_transfer_payout_method_details, account_number: "998877665544"))

      get reimbursement_report_path(report)

      expect(response).to have_http_status(:ok)
      expect(unmasked("998877665544")).to be_empty
      expect(unmasked("021000021")).to be_empty
      expect(doc.css("[data-controller='menu'] .ph-mask").map(&:text).join).to include("••••5544")
      expect(unmasked("••••5544")).to be_empty
    end

    it "keeps wire account numbers, BICs and IDs out of replay" do
      details = build(:wire_payout_method_details, address_line1: "1 Main St", address_city: "London", address_state: "England", address_postal_code: "SW1A 1AA", legal_id: "NATIONAL-ID-99")
      report = report_paid_by(details)

      get reimbursement_report_path(report)

      expect(response).to have_http_status(:ok)
      ["GB29NWBK60161331926819", "NWBKGB2L", "NATIONAL-ID-99"].each { |value| expect(unmasked(value)).to be_empty }
    end

    it "keeps Wise recipient details out of replay" do
      get reimbursement_report_path(report_paid_by(wise_details))

      expect(response).to have_http_status(:ok)
      expect(unmasked("WISE-ACCT-4455")).to be_empty
      expect(unmasked("Ada L. Holder")).to be_empty
    end

    it "keeps the Wise approval details out of replay" do
      html = ApplicationController.render(partial: "reimbursement/reports/wise_information", locals: { report: report_paid_by(wise_details) })

      expect(Nokogiri::HTML5.fragment(html).at_css("table.ph-no-capture").text).to include("WISE-ACCT-4455", "Ada L. Holder")
    end
  end

  describe "bank details on payout and transfer forms" do
    before { allow(ColumnService).to receive(:get).with(/\A\/institutions\//).and_return({ "country_code" => "GB" }) }

    it "excludes the wire and Wise fields of a payout method's edit form" do
      legal_entity = admin.personal_legal_entity
      legal_entity.payout_methods.create!(default: true, details: build(:wire_payout_method_details, address_line1: "1 Main St", address_city: "London", address_state: "England", address_postal_code: "SW1A 1AA", legal_id: "NATIONAL-ID-99"))
      legal_entity.payout_methods.create!(default: false, details: build(:wise_transfer_payout_method_details, account_holder: "Ada L. Holder", bank_name: "Bank of Ada", account_number: "WISE-ACCT-4455"))

      get settings_payouts_path

      expect(response).to have_http_status(:ok)
      ["GB29NWBK60161331926819", "NWBKGB2L", "NATIONAL-ID-99", "WISE-ACCT-4455", "Ada L. Holder", "01/15/1990", "••••6819"].each do |value|
        expect(unmasked(value)).to be_empty
      end
      # The menu controller moves this out of the form when it opens.
      expect(doc.css("[data-controller='date-range-picker']").map(&:parent)).to all(satisfy { |menu| menu.matches?(".ph-no-capture") })
    end

    it "excludes saved recipients and bank fields on the ACH form" do
      event = create(:event)
      create(:payment_recipient, event:, payment_model: "AchTransfer", routing_number: "021000021", account_number: "998877665544")

      get new_event_ach_transfer_path(event)

      expect(response).to have_http_status(:ok)
      expect(unmasked("021000021")).to be_empty
      expect(unmasked("5544")).to be_empty
      expect(doc.css("label:contains('Routing number') + input, label:contains('Account number') + input").map { |input| input["class"] }).to all(match(/ph-(no-capture|mask)/))
    end

    it "excludes saved recipients on the check form" do
      event = create(:event)
      create(
        :payment_recipient,
        event:,
        payment_model: "IncreaseCheck",
        name: "Grace Hopper",
        address_city: "Arlington",
        address_state: "VA"
      )

      get new_event_increase_check_path(event)

      expect(response).to have_http_status(:ok)
      expect(doc.at_css("button.ph-no-capture[data-payment-recipient-recipient-param]")).to be_present
      expect(doc.css("button.ph-no-capture").map(&:text).join(" ")).to include("Grace Hopper", "Arlington")
    end

    it "excludes saved recipients and bank fields on the wire form" do
      event = create(:event)
      create(:payment_recipient, event:, payment_model: "Wire", bic_code: "NWBKGB2L", account_number: "GB29NWBK60161331926819")

      get new_event_wire_path(event)

      expect(response).to have_http_status(:ok)
      expect(unmasked("NWBKGB2L")).to be_empty
      expect(unmasked("6819")).to be_empty
      %w[bic_code account_number legal_id].each do |field|
        inputs = doc.css("[name='wire[#{field}]']")
        expect(inputs).to be_present
        expect(inputs).to all(satisfy { |element| excluded?(element) })
      end
      expect(doc.css("label:contains('SWIFT') + input[disabled], label:contains('Account number') + input[disabled]")).to all(satisfy { |element| excluded?(element) })
    end

    it "excludes bank fields on the wire edit form" do
      wire = build(:wire, event: create(:event), account_number: "GB29NWBK60161331926819", bic_code: "NWBKGB2L")
      wire.run_callbacks(:validation) { true }
      wire.save!(validate: false)

      get edit_wire_path(wire)

      expect(response).to have_http_status(:ok)
      ["GB29NWBK60161331926819", "NWBKGB2L"].each { |value| expect(unmasked(value)).to be_empty }
    end

    it "excludes bank fields on the Wise form" do
      get new_event_wise_transfer_path(create(:event))

      expect(response).to have_http_status(:ok)
      inputs = doc.css("[name='wise_transfer[account_number]'], [name='wise_transfer[iban]']")
      expect(inputs).to be_present
      expect(inputs).to all(satisfy { |element| excluded?(element) })
    end
  end

  describe "authentication secrets" do
    it "excludes the authenticator app's secret, QR code and confirmation code" do
      post user_generate_totp_path(admin)

      expect(response).to have_http_status(:ok)
      expect(unmasked(doc.at_css("#totp input[readonly]")["value"])).to be_empty
      expect(doc.at_css("qr-code")).to(satisfy { |element| excluded?(element) })
      expect(doc.at_css("input[name='code']")).to(satisfy { |element| excluded?(element) })
    end

    it "excludes backup codes and the button that copies them" do
      post user_generate_backup_codes_path(admin)

      expect(response).to have_http_status(:ok)
      copy = doc.at_css("[data-clipboard-text-value]")
      copy["data-clipboard-text-value"].split("\n").each { |code| expect(unmasked(code)).to be_empty }
      expect(copy).to(satisfy { |element| excluded?(element) })
    end

    it "excludes the sudo mode code and the bank details a transfer form resubmits" do
      Flipper.enable(:sudo_mode_2015_07_21, admin)
      allow_any_instance_of(User::Session).to receive(:sudo_mode?).and_return(false)
      event = create(:event, :with_positive_balance)

      post event_ach_transfers_path(event), params: {
        ach_transfer: { recipient_name: "Ada", recipient_email: "ada@example.com", bank_name: "Bank", payment_for: "Snacks", routing_number: "021000021", account_number: "998877665544", amount_money: "600" }
      }

      expect(response).to have_http_status(:unauthorized)
      expect(unmasked("998877665544")).to be_empty
      expect(doc.at_css("input[name='_sudo[login_code]']")).to(satisfy { |element| excluded?(element) })
    end
  end

  describe "account and card numbers" do
    it "excludes the organization's account, routing and BIC numbers" do
      event = create(:event)
      allow_any_instance_of(Column::AccountNumber).to receive(:create_column_account_number)
      Column::AccountNumber.create!(event:, account_number: "987654321098", routing_number: "121145433", bic_code: "CLNOUS66", column_id: "acno_test_2", deposit_only: false)

      get account_number_event_path(event)
      expect(response).to have_http_status(:ok)
      expect(unmasked("121145433")).to be_empty
      expect(unmasked("CLNOUS66")).to be_empty

      get reveal_account_number_event_path(event, show_details: "true", format: :turbo_stream)
      expect(response).to have_http_status(:ok)
      copies = doc.css("template").flat_map { |template| Nokogiri::HTML5.fragment(template.inner_html).css("[data-clipboard-text-value='987654321098']").to_a }
      expect(copies.size).to eq(2)
      expect(copies.map { |copy| copy["class"] }).to all(include("ph-no-capture"))
    end

    it "excludes a card's number, expiration date and CVC, which their copy buttons hold" do
      card = create(:stripe_card, :with_stripe_id, initially_activated: true, card_type: :virtual, stripe_cardholder: create(:stripe_cardholder, user: admin), event: create(:event))
      allow_any_instance_of(StripeCard).to receive(:full_card_number).and_return("4242424242424242")
      allow_any_instance_of(StripeCard).to receive(:cvc).and_return("123")

      get stripe_card_path(card, show_details: true)

      expect(response).to have_http_status(:ok)
      ["4242424242424242", "02/30", "123"].each do |value|
        expect(doc.css("[data-clipboard-text-value='#{value}']").map { |copy| copy["class"] }).to contain_exactly(include("ph-no-capture"))
      end
    end

    it "excludes the entire paper check preview including payee, amount, memo, and bank line" do
      html = ApplicationController.render(partial: "increase_checks/paper_check", locals: { check_number: "1024", date: "", recipient_name: "Ada Payee", amount: 5000, memo: "Secret memo", account_details: OpenStruct.new(routing_number: "121145433", account_number: "987654321098") })
      fragment = Nokogiri::HTML5.fragment(html)

      expect(fragment.at_css("div.ph-no-capture").text).to include("Ada Payee", "Secret memo", "121145433")
    end

    it "excludes an Emburse transaction's raw record" do
      get emburse_transaction_path(create(:emburse_transaction, state: "completed"))

      expect(response).to have_http_status(:ok)
      expect(doc.at_css(".admin-tools.ph-no-capture pre")).to be_present
    end
  end
end
