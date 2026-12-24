# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Application prefills", type: :request do
  it "publishes the agent guide and a link example before sign-in" do
    get apply_llms_path

    expect(response).to have_http_status(:ok)
    expect(response.media_type).to eq("text/plain")
    expect(response.body).to include("150–250 words", "charitable purpose", "#{prefill_applications_url}#teen_led=true")
  end

  it "requires a signed-in applicant to preview or save" do
    [preview_prefill_applications_path, save_prefill_applications_path].each do |path|
      post path, params: { application_prefill: { name: "Example", teen_led: "true" } }
      expect(response).to have_http_status(:redirect)
      expect(response.location).to include(auth_users_path)
    end
    expect(Event::Application.count).to eq(0)
  end

  context "when signed in" do
    let(:user) { create(:user) }

    before do
      session = create(:user_session, user:, expiration_at: 1.day.from_now, verified: true)
      allow_any_instance_of(ApplicationController).to receive(:find_current_session).and_return(session)
    end

    it "only loads the applicant’s own active drafts" do
      other = create(:event_application)
      archived = create(:event_application, user:, archived_at: Time.current)
      submitted = create(:event_application, user:, aasm_state: "submitted")

      [other, archived, submitted].each do |application|
        [preview_prefill_applications_path, save_prefill_applications_path].each do |path|
          post path, params: { application_prefill: { draft: application.to_param, name: "Changed" } }
          expect(response).to have_http_status(:not_found)
          expect(application.reload.name).not_to eq("Changed")
        end
      end
    end

    it "ignores account, submission and adult-only fields for a teen-led project" do
      fields = {
        name: "Robotics", teen_led: "true", annual_budget: 75000, team_size: 99, full_name: "Ignored",
        aasm_state: "approved", address_line1: "Ignored", previously_applied: "false"
      }
      post save_prefill_applications_path, params: { application_prefill: fields }

      draft = user.applications.sole
      expect(response).to redirect_to(personal_info_application_path(draft))
      expect(draft).to have_attributes(name: "Robotics", teen_led: true, team_size: nil, annual_budget: nil,
                                       address_line1: nil, aasm_state: "draft", previously_applied: false)
      expect(user.reload.full_name).not_to eq("Ignored")
    end
  end
end
