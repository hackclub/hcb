# frozen_string_literal: true

require "rails_helper"

RSpec.describe "OAuth applications", type: :request do
  let_it_be(:admin) { create(:user, :make_admin) }
  let_it_be(:poc) { create(:user, email: "poc@hackclub.com") }

  before do
    admin_session = create(:user_session, user: admin, verified: true, expiration_at: 1.hour.from_now)

    allow_any_instance_of(SessionsHelper)
      .to receive(:find_current_session)
      .and_return(admin_session)
  end

  def create_application(owner_email:)
    post "/api/v4/oauth/applications", params: {
      doorkeeper_application: { name: "Test App", redirect_uri: "https://example.com/callback", owner_email: }
    }
  end

  it "assigns the point of contact by email" do
    create_application(owner_email: poc.email)

    expect(Doorkeeper::Application.sole.owner).to eq(poc)
  end

  it "keeps the point of contact when updating without an email" do
    application = Doorkeeper::Application.create!(name: "Test App", redirect_uri: "https://example.com/callback", owner: poc)

    patch "/api/v4/oauth/applications/#{application.id}", params: { doorkeeper_application: { name: "Renamed" } }

    expect(application.reload).to have_attributes(name: "Renamed", owner: poc)
  end

  it "shows the point of contact" do
    application = Doorkeeper::Application.create!(name: "Test App", redirect_uri: "https://example.com/callback", owner: poc)

    get "/api/v4/oauth/applications/#{application.id}"

    expect(response).to have_http_status(:ok)
    expect(response.body).to include(poc.email)
  end

  it "shows the secret once, with a warning, right after creation" do
    create_application(owner_email: poc.email)
    follow_redirect!

    expect(response.body).to include("It won&#39;t be shown again.")

    get "/api/v4/oauth/applications/#{Doorkeeper::Application.sole.id}"

    expect(response.body).not_to include("It won&#39;t be shown again.")
    expect(response.body).to include("the secret is only shown once")
  end

  it "regenerates the secret and shows the new one once" do
    application = Doorkeeper::Application.create!(name: "Test App", redirect_uri: "https://example.com/callback", owner: poc)
    old_secret = application.plaintext_secret

    post "/api/v4/oauth/applications/#{application.id}/regenerate_secret"
    follow_redirect!

    expect(response.body).to include("Secret regenerated.")
    expect(response.body).to include("It won&#39;t be shown again.")
    expect(application.reload.secret_matches?(old_secret)).to be(false)

    new_secret = response.body[/<code class="bg-light" id="secret">([^<]+)<\/code>/, 1]
    expect(application.secret_matches?(new_secret)).to be(true)
  end

  it "hides the secret and doesn't regenerate it for non-confidential applications" do
    application = Doorkeeper::Application.create!(name: "Test App", redirect_uri: "https://example.com/callback", owner: poc, confidential: false)
    old_secret = application.plaintext_secret

    get "/api/v4/oauth/applications/#{application.id}"

    expect(response.body).not_to include('id="secret"')
    expect(response.body).not_to include("Regenerate secret")

    post "/api/v4/oauth/applications/#{application.id}/regenerate_secret"

    expect(response).to redirect_to("/api/v4/oauth/applications/#{application.id}")
    expect(application.reload.secret_matches?(old_secret)).to be(true)
  end

  it "doesn't let non-admins regenerate the secret" do
    application = Doorkeeper::Application.create!(name: "Test App", redirect_uri: "https://example.com/callback", owner: poc)
    old_secret = application.plaintext_secret
    session = create(:user_session, user: poc, verified: true, expiration_at: 1.hour.from_now)
    allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(session)

    post "/api/v4/oauth/applications/#{application.id}/regenerate_secret"

    expect(response).to redirect_to(root_path)
    expect(application.reload.secret_matches?(old_secret)).to be(true)
  end

  it "lists the point of contact" do
    Doorkeeper::Application.create!(name: "Test App", redirect_uri: "https://example.com/callback", owner: poc)

    get "/api/v4/oauth/applications"

    expect(response).to have_http_status(:ok)
    expect(response.body).to include(poc.email)
  end
end
