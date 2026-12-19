# frozen_string_literal: true

require "rails_helper"

RSpec.describe UsersController do
  include SessionSupport
  render_views

  let(:user) { create(:user) }
  let(:event) { create(:event, name: "Scrapyard") }

  before do
    create(:organizer_position, user:, event:)
    create_session(user, verified: true)
  end

  def switch(type)
    Nokogiri::HTML(response.body).at_css("input[type=checkbox][name='notification_settings[#{type}]']")
  end

  describe "#edit_notifications" do
    it "shows a switch for every notification type, on by default" do
      get :edit_notifications

      expect(response).to have_http_status(:ok)
      Notification.types.each do |type|
        expect(switch(type.key)).to be_present, "no switch for #{type.key}"
        expect(switch(type.key)["checked"]).to be_present
        expect(response.body).to include(ERB::Util.html_escape(type.name))
      end
      expect(response.body).to include("Card charges")
      expect(response.body).to include(settings_notifications_path(event_id: event.slug))
    end

    it "shows what they turned off, and which organizations they customized" do
      user.update!(comment_notifications: :my_threads)
      Notification::Setting.choose!(user:, frequencies: { "donation.received" => "off" })
      Notification::Setting.choose!(user:, event:, frequencies: { "invoice.paid" => "off", "invoice.sent" => "off" })

      get :edit_notifications

      expect(switch("donation.received")["checked"]).to be_nil
      expect(switch("comment.all_threads")["checked"]).to be_nil # from the old comment setting
      expect(switch("comment.my_threads")["checked"]).to be_present
      expect(switch("invoice.paid")["checked"]).to be_present # only off for Scrapyard
      expect(response.body).to include("2 custom settings")
    end

    it "shows one organization's settings on top of their defaults" do
      Notification::Setting.choose!(user:, frequencies: { "donation.received" => "off" })
      Notification::Setting.choose!(user:, event:, frequencies: { "invoice.paid" => "off" })

      get :edit_notifications, params: { event_id: event.slug }

      expect(response).to have_http_status(:ok)
      expect(switch("donation.received")["checked"]).to be_nil # their default
      expect(switch("invoice.paid")["checked"]).to be_nil # changed here
      expect(switch("invoice.sent")["checked"]).to be_present
      expect(response.body.scan("Custom</span>").size).to eq(1)
      expect(response.body).to include("Reset to defaults")
      expect(response.body).not_to include("Card charges")
    end

    it "doesn't offer a reset for an organization they haven't customized" do
      get :edit_notifications, params: { event_id: event.slug }

      expect(response.body).not_to include("Reset to defaults")
    end

    # Emails link to the organization they're about, and reach people who
    # aren't on its team (anymore).
    it "falls back to their defaults for an organization they aren't on the team of" do
      get :edit_notifications, params: { event_id: create(:event).slug }
      expect(response).to redirect_to(settings_notifications_path)

      get :edit_notifications, params: { event_id: "no-such-organization" }
      expect(response).to redirect_to(settings_notifications_path)
    end

    it "lists no organizations for someone who isn't on any team" do
      user.organizer_positions.destroy_all

      get :edit_notifications

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("Want different emails about one organization?")
    end

    context "as staff looking at someone else's settings" do
      let(:staff) { create(:user, :make_auditor) }

      before do
        create_session(staff, verified: true)
        Notification::Setting.choose!(user:, event:, frequencies: { "invoice.paid" => "off" })
      end

      it "shows an auditor their settings, read-only" do
        get :edit_notifications, params: { id: user.slug, event_id: event.slug }

        expect(response).to have_http_status(:ok)
        expect(switch("invoice.paid")["checked"]).to be_nil
        expect(switch("invoice.paid")["disabled"]).to be_present
        expect(response.body).not_to include("Reset to defaults")
        expect(response.body).to include(notifications_user_path(user))
      end

      it "sends them to that user's defaults, not their own, for an organization the user isn't on" do
        get :edit_notifications, params: { id: user.slug, event_id: create(:event).slug }

        expect(response).to redirect_to(notifications_user_path(user))
      end
    end

    it "doesn't show someone else's settings to a regular user" do
      get :edit_notifications, params: { id: create(:user).slug }

      expect(response).not_to be_successful
    end
  end
end
