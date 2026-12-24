# frozen_string_literal: true

require "rails_helper"

RSpec.describe "The admin logo", type: :request do
  let_it_be(:admin) { create(:user, :make_admin) }
  let(:page) { Nokogiri::HTML(response.body) }
  let(:favicons) { page.css("link[rel='icon']").map { |link| link["href"] } }
  let(:sidebar_logo) { page.at_css("img[name='header-logo']")["src"] }

  before do
    session = create(:user_session, user: admin, verified: true, expiration_at: 1.hour.from_now)
    allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(session)
    allow_any_instance_of(AdminController).to receive(:pending_task).and_return(0)
  end

  context "with the sidebar flag" do
    before { Flipper.enable(Admin::SidebarLayout::FLAG, admin) }

    it "is the favicon and the sidebar's logo on admin pages" do
      get admin_index_path

      expect(response).to have_http_status(:ok)
      expect(favicons).to all(match(/logo-admin/))
      expect(favicons.size).to eq(2)
      expect(sidebar_logo).to match(/logo-admin/)
    end

    it "stays off the rest of HCB" do
      get root_path

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("logo-admin")
    end
  end

  context "without the sidebar flag" do
    it "leaves admin pages with HCB's own favicon and logo" do
      get events_admin_index_path

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("logo-admin")
    end
  end
end
