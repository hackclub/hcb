# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Application prefills", type: :request do
  it "publishes the agent guide and a link example before sign-in" do
    get apply_llms_path

    expect(response).to have_http_status(:ok)
    expect(response.headers["X-Robots-Tag"]).to be_nil
    expect(response.media_type).to eq("text/plain")
    expect(response.body).to include("return the prefilled link in your first reply", "Skip questions you can already answer", "Ask one or two related questions")
    expect(response.body).to include("150–250 words", "charitable purpose", "#{prefill_applications_url}#teen_led=false")
    Event::ApplicationPrefillsController::FIELDS.each do |field|
      expect(response.body).to include("- #{field} —")
    end
  end

  it "allows a new project preview before sign-in but requires authentication to save" do
    post preview_prefill_applications_path, params: { application_prefill: { name: "Example", teen_led: "false" } }
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Example")

    post save_prefill_applications_path, params: { application_prefill: { name: "Example", teen_led: "false" } }
    expect(response).to have_http_status(:redirect)
    expect(response.location).to include(auth_users_path)
    expect(Event::Application.count).to eq(0)
  end

  it "does not reveal a saved draft through a public preview" do
    draft = create(:event_application)
    post preview_prefill_applications_path, params: { application_prefill: { draft: draft.to_param } }
    expect(response).to have_http_status(:not_found)
    expect(response.body).not_to include(draft.name)
  end

  context "when signed in" do
    let(:user) { create(:user) }

    before do
      session = create(:user_session, user:, expiration_at: 1.day.from_now, verified: true)
      allow_any_instance_of(ApplicationController).to receive(:find_current_session).and_return(session)
    end

    it "only loads the applicant’s own active adult drafts" do
      other = create(:event_application, teen_led: false)
      archived = create(:event_application, user:, teen_led: false, archived_at: Time.current)
      submitted = create(:event_application, user:, teen_led: false, aasm_state: "submitted")
      teen = create(:event_application, user:, teen_led: true)
      unconfirmed = create(:event_application, user:, teen_led: nil)

      [other, archived, submitted, teen, unconfirmed].each do |application|
        [preview_prefill_applications_path, save_prefill_applications_path].each do |path|
          post path, params: { application_prefill: { draft: application.to_param, teen_led: "false", name: "Changed" } }
          expect(response).to have_http_status(:not_found)
          expect(application.reload.name).not_to eq("Changed")
        end
      end
    end

    it "discards a hidden funding source when the applicant cleared the amount" do
      post save_prefill_applications_path, params: { application_prefill: { name: "Workshops", teen_led: "false", funding_source: "Old grant" } }

      expect(user.applications.sole).to have_attributes(committed_amount: nil, funding_source: nil)
    end

    it "rejects teen-led prefill links" do
      [preview_prefill_applications_path, save_prefill_applications_path].each do |path|
        ["true", nil].each do |age|
          post path, params: { application_prefill: { name: "Robotics", teen_led: age } }
          expect(response).to have_http_status(:bad_request)
        end
      end
      expect(user.applications).to be_empty
    end
  end
end
