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
      setting = ActiveRecord::Base.transaction do
        # Card charge notifications are per person, not per organization
        @user.update!(charge_notifications:) if @event.nil? && charge_notifications

        if reset_type
          Notification::Setting.reset!(user: @user, event: @event, type: reset_type)
        else
          Notification::Setting.choose!(user: @user, event: @event, frequencies:)
        end
      end

      respond_to do |format|
        # The page saves each switch as it's flipped, and only needs telling that it worked
        format.turbo_stream { render turbo_stream: [turbo_stream.update("notification_settings_saved", partial: "users/notification_settings/saved"), *row_streams(setting)] }
        format.html { redirect_to settings_page, flash: { success: @event ? "Saved #{whose} notification settings for #{@event.name}." : "Saved #{whose} notification settings." } }
      end
    rescue ActiveRecord::RecordInvalid
      # Only reachable by submitting values the page doesn't offer
      redirect_to settings_page, flash: { error: "We couldn’t save those settings. Please try again." }
    end

    # Goes back to their defaults for one organization
    def destroy
      name = @event&.name
      Notification::Setting.where(user: @user, event: @event).destroy_all if @event
      # Back to the page for all organizations: this one no longer has settings of its own
      @event = nil

      redirect_to settings_page, flash: (name ? { success: "#{name} now uses #{whose} default notification settings." } : {})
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

    # The page has a switch each for email and SMS; the column holds the combination
    def charge_notifications
      channels = params[:charge_notifications]
      return unless channels.is_a?(ActionController::Parameters)

      email = channels[:email] == "1"
      sms = channels[:sms] == "1"

      if email && sms then "email_and_sms"
      elsif email then "email"
      elsif sms then "sms"
      else "nothing"
      end
    end

    # The type whose setting for this organization is being undone, if any
    def reset_type
      Notification::Type[params[:reset]] if @event && Notification::Type.exists?(params[:reset])
    end

    # What to redraw on an organization's page, where each row shows whether
    # it differs from their settings for all organizations.
    def row_streams(setting)
      return [] if @event.nil?

      if reset_type
        # The switch itself goes back to what it follows, so the whole row
        preferences = Notification::Preferences.new([@user], events: [@event])
        [turbo_stream.replace("#{dom_id_for(reset_type)}_row", partial: "users/notification_settings/type", locals: { type: reset_type, user: @user, event: @event, disabled: false, enabled: preferences.notify?(@user, reset_type, event: @event) })]
      else
        frequencies.keys.flat_map do |key|
          type = Notification::Type[key]
          [:dot, :undo].map do |part|
            turbo_stream.replace("#{dom_id_for(type)}_#{part}", partial: "users/notification_settings/customized", locals: { type:, part:, customized: setting.customized?(type) })
          end
        end
      end
    end

    def dom_id_for(type)
      "notification_#{type.key.parameterize(separator: "_")}"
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
