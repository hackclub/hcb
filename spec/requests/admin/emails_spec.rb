# frozen_string_literal: true

require "rails_helper"

RSpec.describe "GET /admin/emails", type: :request do
  let_it_be(:admin) { create(:user, :make_admin) }

  before do
    admin_session = create(:user_session, user: admin, verified: true, expiration_at: 1.hour.from_now)

    allow_any_instance_of(SessionsHelper)
      .to receive(:find_current_session)
      .and_return(admin_session)
  end

  # Ordered so that neither `id` nor insertion order matches `sent_at desc`.
  let!(:oldest) { Ahoy::Message.create!(subject: "Upload a receipt", sent_at: 3.days.ago) }
  let!(:newest) { Ahoy::Message.create!(subject: "Upload a receipt", sent_at: 1.hour.ago) }
  let!(:middle) { Ahoy::Message.create!(subject: "Upload a receipt", sent_at: 1.day.ago) }

  # The rendered row order, taken from each row's modal trigger.
  def listed_ids
    response.body.scan(/data-modal="message_(\d+)"/).flatten.map(&:to_i)
  end

  it "lists emails newest first" do
    get "/admin/emails"

    expect(response).to have_http_status(:ok)
    expect(listed_ids).to eq([newest.id, middle.id, oldest.id])
  end

  it "lists search results newest first" do
    get "/admin/emails", params: { q: "receipt" }

    expect(response).to have_http_status(:ok)
    expect(listed_ids).to eq([newest.id, middle.id, oldest.id])
  end

  # Anyone can create this user by submitting the address on the sign-in page,
  # and without a name set, User#name is the part of the email before the "@"
  [false, true].each do |redesign|
    it "escapes the recipient's name in the modal title with the redesign #{redesign ? "on" : "off"}" do
      redesign ? Flipper.enable(Admin::SidebarLayout::FLAG, admin) : Flipper.disable(Admin::SidebarLayout::FLAG)
      recipient = create(:user, full_name: nil, email: %("<img src=//example.com/t.gif>"@example.org))
      message = Ahoy::Message.create!(user: recipient, to: recipient.email, subject: "Login code", sent_at: 1.minute.ago)

      get "/admin/emails"

      expect(response).to have_http_status(:ok)
      page = Nokogiri::HTML5(response.body)
      expect(page.at_css("#message_#{message.id}_title").text).to eq(%(Email to "<img src=//example.com/t.gif>"))
      expect(page.css("img[src*='example.com/t.gif']")).to be_empty
    end
  end
end
