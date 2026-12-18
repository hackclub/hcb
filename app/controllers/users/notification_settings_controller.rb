# frozen_string_literal: true

module Users
  # Saves the notification settings page (users#edit_notifications): someone's
  # defaults, or what they changed for one organization when `event_id` is given.
  class NotificationSettingsController < ApplicationController
    # Before anything is looked up for them, so that who is on which team isn't
    # given away by a "not found".
    before_action :set_and_authorize_user
    before_action :set_event

    def update
      ActiveRecord::Base.transaction do
        Notification::Setting.choose!(user: @user, event: @event, frequencies:)
        # Card charge notifications are per person, not per organization
        @user.update!(charge_notifications:) if @event.nil? && charge_notifications
      end

      redirect_to settings_page, flash: { success: @event ? "Saved #{whose} notification settings for #{@event.name}." : "Saved #{whose} notification settings." }
    rescue ActiveRecord::RecordInvalid
      # Only reachable by submitting values the page doesn't offer
      redirect_to settings_page, flash: { error: "We couldn’t save those settings. Please try again." }
    end

    # Goes back to their defaults for one organization
    def destroy
      return redirect_to(settings_page) if @event.nil?

      Notification::Setting.where(user: @user, event: @event).destroy_all

      redirect_to settings_page, flash: { success: "#{@event.name} now uses #{whose} default notification settings." }
    end

    private

    def set_and_authorize_user
      @user = User.friendly.find(params[:user_id])

      authorize! @user, to: :update?
    end

    # Only organizations they're on the team of have settings of their own.
    # The same ones the settings page lists (users#edit_notifications).
    def set_event
      @event = @user.events.not_hidden.find_by!(slug: params[:event_id]) if params[:event_id].present?
    end

    # Staff can save someone else's settings
    def whose
      @user == current_user ? "your" : "their"
    end

    def charge_notifications
      params[:charge_notifications].presence_in(User.charge_notifications.keys)
    end

    def frequencies
      settings = params[:notification_settings]
      return {} unless settings.is_a?(ActionController::Parameters)

      settings.permit(*Notification.types.map(&:key)).to_h
    end

    def settings_page
      if @user == current_user
        settings_notifications_path(event_id: @event)
      else
        notifications_user_path(@user, event_id: @event)
      end
    end

  end
end
