# frozen_string_literal: true

require "rails_helper"

RSpec.describe SetEvent, type: :controller do
  include SessionSupport

  controller(ApplicationController) do
    include SetEvent

    skip_after_action :verify_authorized
    before_action :set_event

    def show
      render plain: @event.slug
    end
  end

  let_it_be(:event) { create(:event) }

  context "as staff" do
    before { create_session(create(:user, :make_auditor), verified: true) }

    it "finds an organization by its database ID" do
      get :show, params: { id: event.id }

      expect(response.body).to eq(event.slug)
    end

    it "sends a URL that matches nothing to the admin org search" do
      get :show, params: { id: "no-such-org" }

      expect(response).to redirect_to(events_admin_index_path(q: "no-such-org"))
      expect(flash[:error]).to eq("We couldn’t find that organization!")
    end
  end

  {
    "the organization's manager"        => ->(event) { create(:organizer_position, event:, role: :manager).user },
    "an admin pretending not to be one" => ->(_event) { create(:user, :make_admin, pretend_is_not_admin: true) },
  }.each do |who, user|
    context "as #{who}" do
      before { create_session(instance_exec(event, &user), verified: true) }

      it "finds an organization by its slug only" do
        get :show, params: { id: event.slug }
        expect(response.body).to eq(event.slug)

        get :show, params: { id: event.id }
        expect(response).to redirect_to(root_path)
        expect(flash[:error]).to eq("We couldn’t find that organization!")
      end
    end
  end
end
