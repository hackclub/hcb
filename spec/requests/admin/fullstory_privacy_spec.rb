# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin FullStory privacy masking", type: :request do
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

  def with_sidebar_layout(enabled)
    enabled ? Flipper.enable(Admin::SidebarLayout::FLAG, admin) : Flipper.disable(Admin::SidebarLayout::FLAG)
  end

  describe "layout masking" do
    it "masks the content area, flash, tooltips, and shared popover on the sidebar layout while keeping sidebar nav unmasked" do
      with_sidebar_layout(true)

      get users_admin_index_path

      expect(response).to have_http_status(:ok)
      expect(doc.at_css("article.admin-app__content.fs-mask #main")).to be_present
      expect(doc.at_css("#tooltip-container.fs-mask")).to be_present
      expect(doc.at_css("#flash-container.fs-mask")).to be_present
      expect(doc.at_css("#shared_popover.fs-mask")).to be_present
      expect(doc.at_css("aside#sidebar")["class"]).not_to include("fs-mask")
      expect(doc.at_css("aside#sidebar").ancestors(".fs-mask, .fs-exclude")).to be_empty
    end

    it "masks main content, flash, and tooltips on the legacy admin layout" do
      with_sidebar_layout(false)

      get users_admin_index_path

      expect(response).to have_http_status(:ok)
      expect(doc.at_css("#main.fs-mask")).to be_present
      expect(doc.at_css("#tooltip-container.fs-mask")).to be_present
      expect(doc.at_css("#flash-container.fs-mask")).to be_present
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
          excluded_text = doc.css("td.fs-exclude").map(&:text).join(" ")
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
          excluded_cells = doc.css("td.fs-exclude").map { |td| td.text.strip }
          expect(excluded_cells).to include("987654321098", "121145433")
        end

        it "excludes the Tax1099 import tool" do
          get new_admin_tax1099_import_path

          expect(response).to have_http_status(:ok)
          expect(doc.at_css("[data-controller='tax1099-import'].fs-exclude")).to be_present
        end

        it "excludes W9 list rows and upload form" do
          get admin_w9s_path
          expect(response).to have_http_status(:ok)
          expect(doc.at_css("tbody.fs-exclude")).to be_present

          get new_admin_w9_path
          expect(response).to have_http_status(:ok)
          expect(doc.at_css("form.fs-exclude")).to be_present
        end

        it "excludes tax forms and legal entities tables" do
          get admin_tax_forms_path
          expect(response).to have_http_status(:ok)
          expect(doc.at_css("tbody.fs-exclude")).to be_present

          get admin_legal_entities_path
          expect(response).to have_http_status(:ok)
          expect(doc.at_css("tbody.fs-exclude")).to be_present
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
            recipient_country: "US"
          )
          wire.run_callbacks(:validation) { true }
          wire.save!(validate: false)

          get wire_process_admin_path(wire)

          expect(response).to have_http_status(:ok)
          excluded_text = doc.css(".fs-exclude").map(&:text).join(" ")
          expect(excluded_text).to include("Grace Hopper", "grace@example.com", "HIBKUS44", "111122223333", "42 Main St")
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
          expect(doc.at_css("iframe.fs-exclude")).to be_present
          expect(doc.at_css("title")&.text.to_s).not_to include("Your private login code 123456")
        end

        it "masks user admin page, excludes email/record inspector, and omits user name from <title>" do
          target = create(:user, full_name: "Katherine Johnson", email: "katherine@example.com")

          get admin_user_path(target)

          expect(response).to have_http_status(:ok)
          expect(doc.at_css("title").text).not_to include("Katherine Johnson")
          excluded_text = doc.css(".fs-exclude").map(&:text).join(" ")
          expect(excluded_text).to include("katherine@example.com")

          if sidebar
            expect(doc.at_css("#main h2").text.squish).to eq("Katherine Johnson")
            expect(doc.at_css("details.fs-exclude")).to be_present
          else
            expect(doc.at_css("turbo-frame#settings.fs-mask")).to be_present
            expect(doc.at_css(".admin-tools.fs-exclude")).to be_present
          end
        end
      end
    end
  end
end
