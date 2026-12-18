# frozen_string_literal: true

require "rails_helper"

RSpec.describe Users::NotificationSettingsController do
  include SessionSupport

  let(:user) { create(:user, charge_notifications: :email_and_sms) }
  let(:event) { create(:event, name: "Scrapyard") }

  before { create(:organizer_position, user:, event:) }

  def defaults = Notification::Setting.find_by(user:, event: nil)

  def override = Notification::Setting.find_by(user:, event:)

  describe "#update" do
    before { create_session(user, verified: true) }

    it "saves their defaults and how they hear about card charges" do
      patch :update, params: {
        user_id: user.slug,
        notification_settings: { "donation.received" => "off", "invoice.paid" => "instant" },
        charge_notifications: "sms"
      }

      expect(response).to redirect_to(settings_notifications_path)
      expect(flash[:success]).to eq("Saved your notification settings.")
      expect(defaults.config).to eq("donation.received" => "off")
      expect(user.reload.charge_notifications).to eq("sms")
    end

    it "saves what they change for one organization, and leaves card charges alone" do
      patch :update, params: {
        user_id: user.slug, event_id: event.slug,
        notification_settings: { "donation.received" => "off" },
        charge_notifications: "nothing"
      }

      expect(response).to redirect_to(settings_notifications_path(event_id: event.slug))
      expect(flash[:success]).to eq("Saved your notification settings for Scrapyard.")
      expect(override.config).to eq("donation.received" => "off")
      expect(defaults).to be_nil
      expect(user.reload.charge_notifications).to eq("email_and_sms")
    end

    it "ignores types and parameters the page doesn't offer" do
      patch :update, params: {
        user_id: user.slug,
        notification_settings: { "donation.received" => "off", "made.up" => "off" },
        charge_notifications: "carrier_pigeon"
      }

      expect(defaults.config).to eq("donation.received" => "off")
      expect(user.reload.charge_notifications).to eq("email_and_sms")
    end

    it "saves nothing when given a frequency that doesn't exist" do
      patch :update, params: {
        user_id: user.slug,
        notification_settings: { "donation.received" => "off", "invoice.paid" => "hourly" },
        charge_notifications: "sms"
      }

      expect(response).to redirect_to(settings_notifications_path)
      expect(flash[:error]).to be_present
      expect(defaults).to be_nil
      expect(user.reload.charge_notifications).to eq("email_and_sms")
    end

    it "copes with a submission that has no settings in it, or junk where they should be" do
      patch :update, params: { user_id: user.slug }
      expect(response).to redirect_to(settings_notifications_path)

      patch :update, params: { user_id: user.slug, notification_settings: "off" }
      expect(response).to redirect_to(settings_notifications_path)

      patch :update, params: { user_id: user.slug, notification_settings: { "donation.received" => { "off" => "1" } } }
      expect(response).to redirect_to(settings_notifications_path)

      expect(defaults.config).to eq({})
    end

    it "404s for an organization they aren't on the team of" do
      expect {
        patch :update, params: { user_id: user.slug, event_id: create(:event).slug, notification_settings: { "donation.received" => "off" } }
      }.to raise_error(ActiveRecord::RecordNotFound)

      expect(Notification::Setting.count).to eq(0)
    end

    it "404s for a hidden organization, which the settings page doesn't list either" do
      event.update!(hidden_at: Time.current)

      expect {
        patch :update, params: { user_id: user.slug, event_id: event.slug, notification_settings: { "donation.received" => "off" } }
      }.to raise_error(ActiveRecord::RecordNotFound)

      expect(Notification::Setting.count).to eq(0)
    end
  end

  describe "#destroy" do
    before do
      create_session(user, verified: true)
      Notification::Setting.choose!(user:, frequencies: { "invoice.paid" => "off" })
      Notification::Setting.choose!(user:, event:, frequencies: { "donation.received" => "off" })
    end

    it "goes back to their defaults for that organization only" do
      delete :destroy, params: { user_id: user.slug, event_id: event.slug }

      expect(response).to redirect_to(settings_notifications_path(event_id: event.slug))
      expect(flash[:success]).to eq("Scrapyard now uses your default notification settings.")
      expect(override).to be_nil
      expect(defaults.config).to eq("invoice.paid" => "off")
    end

    it "never resets their defaults" do
      delete :destroy, params: { user_id: user.slug }

      expect(response).to redirect_to(settings_notifications_path)
      expect(defaults.config).to eq("invoice.paid" => "off")
      expect(override).to be_present
    end
  end

  describe "who can change someone's settings" do
    let(:params) { { user_id: user.slug, event_id: event.slug, notification_settings: { "donation.received" => "off" } } }

    it "lets an admin, and sends them back to that user's page" do
      create_session(create(:user, :make_admin), verified: true)

      patch :update, params: params

      expect(response).to redirect_to(notifications_user_path(user, event_id: event.slug))
      expect(flash[:success]).to eq("Saved their notification settings for Scrapyard.")
      expect(override.config).to eq("donation.received" => "off")
    end

    [
      ["an auditor", -> { create(:user, :make_auditor) }],
      ["a teammate", -> { create(:user).tap { |teammate| create(:organizer_position, user: teammate, event:, role: :manager) } }],
      ["a stranger", -> { create(:user) }],
    ].each do |who, build|
      it "doesn't let #{who} update or reset them" do
        Notification::Setting.choose!(user:, event:, frequencies: { "invoice.paid" => "off" })
        create_session(instance_exec(&build), verified: true)

        patch :update, params: params
        expect(response).not_to be_successful
        delete :destroy, params: params.slice(:user_id, :event_id)
        expect(response).not_to be_successful

        expect(override.config).to eq("invoice.paid" => "off")
      end
    end

    # Otherwise a 404 here, against a 403 for an organization they are on,
    # would tell anyone who is on which team.
    it "turns a stranger away the same way whether or not the user is on the organization's team" do
      create_session(create(:user), verified: true)

      patch :update, params: params
      on_team = [response.status, response.location]
      patch :update, params: params.merge(event_id: create(:event).slug)

      expect([response.status, response.location]).to eq(on_team)
    end

    it "requires signing in" do
      patch :update, params: params

      expect(response).to redirect_to(/\/users\/auth/)
      expect(Notification::Setting.count).to eq(0)
    end
  end
end
