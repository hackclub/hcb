# frozen_string_literal: true

module Api
  module V5
    # Which of the mobile app's other icons someone has earned.
    class AppIcons
      def initialize(user)
        @user = user
      end

      def to_h
        {
          frc: @user.events.robotics_team.any?,
          admin: @user.admin_override_pretend?,
          platinum: @user.stripe_cards.platinum.any?,
          testflight: Flipper.enabled?(:mobile_testflight_icon, @user),
          hackathon_grant: hackathon_grant?,
          premium: premium?,
        }
      end

      private

      def hackathon_grant?
        @user.events.joins(:incoming_disbursements)
             .exists?(["disbursements.source_event_id = ? AND disbursements.aasm_state IN ('pending', 'in_transit', 'deposited')", EventMappingEngine::EventIds::HACKATHON_GRANT_FUND])
      end

      def premium?
        OrganizerPosition.joins(:user).where(event_id: @user.events.select(:id)).merge(User.where(teenager: true).active)
                         .group(:event_id).having("COUNT(users.id) >= 10").exists?
      end

    end
  end
end
