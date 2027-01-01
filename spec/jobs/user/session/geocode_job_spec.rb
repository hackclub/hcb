# frozen_string_literal: true

require "rails_helper"

RSpec.describe User::Session::GeocodeJob do
  let(:user) { create(:user) }

  def stub_lookup(*results)
    allow(Geocoder).to receive(:search).and_return(results)
  end

  it "saves where the session's IP address is" do
    session = create(:user_session, user:, ip: "8.8.8.8")
    stub_lookup(double(latitude: 37.386, longitude: -122.0838, coordinates: [37.386, -122.0838]))

    described_class.perform_now(session)

    expect(session.reload).to have_attributes(latitude: 37.386, longitude: -122.0838)
  end

  it "still sends the new login email when the location can't be found" do
    session = create(:user_session, user:, ip: "8.8.8.8")
    stub_lookup

    expect { described_class.perform_now(session, notify_new_login: true) }
      .to have_enqueued_mail(User::SessionMailer, :new_login).with(user_session: session)
  end

  describe "when a session is created" do
    it "doesn't look the location up until later" do
      expect(Geocoder).not_to receive(:search)

      expect { create(:user_session, user:, ip: "8.8.8.8") }.to have_enqueued_job(described_class)
    end

    it "asks for the new login email only on a device the user hasn't used before" do
      first = create(:user_session, user:, ip: "8.8.8.8", fingerprint: "laptop")
      known = create(:user_session, user:, ip: "8.8.8.8", fingerprint: "laptop")
      new = create(:user_session, user:, ip: "8.8.8.8", fingerprint: "phone")
      impersonated = create(:user_session, user:, ip: "8.8.8.8", fingerprint: "admin", impersonated_by: create(:user, access_level: :admin))

      expect(described_class).to have_been_enqueued.with(first, notify_new_login: false)
      expect(described_class).to have_been_enqueued.with(known, notify_new_login: false)
      expect(described_class).to have_been_enqueued.with(new, notify_new_login: true)
      expect(described_class).to have_been_enqueued.with(impersonated, notify_new_login: false)
    end

    it "emails about a new device right away when there is no IP address to look up" do
      create(:user_session, user:, fingerprint: "laptop")

      expect { create(:user_session, user:, fingerprint: "phone") }
        .to have_enqueued_mail(User::SessionMailer, :new_login)
    end
  end
end
