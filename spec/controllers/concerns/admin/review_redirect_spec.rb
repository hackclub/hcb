# frozen_string_literal: true

require "rails_helper"

RSpec.describe Admin::ReviewRedirect, type: :controller do
  include SessionSupport

  controller(ApplicationController) do
    include Admin::ReviewRedirect

    skip_after_action :verify_authorized

    def approve
      redirect_after_review "/admin/process", flash: { success: "Done" }
    end
  end

  let_it_be(:admin) { create(:user, :make_admin) }

  before do
    routes.draw do
      post "approve" => "anonymous#approve"
    end
    create_session(admin, verified: true)
    request.env["HTTP_REFERER"] = "http://test.host/admin/wires?page=2"
  end

  context "without the sidebar flag" do
    it "always redirects to the process screen" do
      post :approve

      expect(response).to redirect_to("/admin/process")
      expect(flash[:success]).to eq("Done")
    end
  end

  context "with the sidebar flag" do
    before { Flipper.enable(Admin::SidebarLayout::FLAG, admin) }

    it "goes back to where the review started" do
      post :approve

      expect(response).to redirect_to("/admin/wires?page=2")
    end

    it "closes the popover the review was done in" do
      request.env["HTTP_REFERER"] = "http://test.host/admin/wires?page=2&popover=%2Fadmin%2F1%2Fwire_process"

      post :approve

      expect(response).to redirect_to("/admin/wires?page=2")
    end

    it "drops an emptied query string" do
      request.env["HTTP_REFERER"] = "http://test.host/admin/wires?popover=%2Fadmin%2F1%2Fwire_process"

      post :approve

      expect(response).to redirect_to("/admin/wires")
    end

    it "ignores a referrer on another host" do
      request.env["HTTP_REFERER"] = "https://example.com/admin/wires"

      post :approve

      expect(response).to redirect_to("/admin/process")
    end

    it "falls back to the process screen without a referrer" do
      request.env.delete("HTTP_REFERER")

      post :approve

      expect(response).to redirect_to("/admin/process")
    end
  end
end
