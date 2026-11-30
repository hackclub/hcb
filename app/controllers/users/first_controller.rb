# frozen_string_literal: true

module Users
  class FirstController < ApplicationController
    include UsersHelper

    skip_after_action :verify_authorized
    skip_before_action :signed_in_user
    invisible_captcha only: [:create], honeypot: :remember_me

    def index
      return redirect_to welcome_first_index_path unless signed_in?(allow_unverified: true) && current_user(allow_unverified: true).affiliations.any?

      load_team_community
    end

    def team
      if ["ftc", "fll"].include?(params[:league])
        return render json: { error: "Team prefill is unsupported for #{params[:league]}" }, status: :not_found
      end

      result = Event::Affiliation.tba_lookup(params[:league], params[:team_number])

      if result.nil?
        return render json: { error: "Team not found" }, status: :not_found
      end

      render json: result
    end

    def sign_out
      helpers.sign_out
      helpers.forget_remembered_organizations!

      redirect_to auth_users_path
    end

    def new
      return redirect_to first_index_path if signed_in?(allow_unverified: true) && current_user(allow_unverified: true).affiliations.any?

      @referral_link_slug = Referral::Link.find_by(slug: params[:referral])&.slug if params[:referral].present?
      @user_referral = params[:referred_by] if params[:referred_by].present?
      @user = User.new(affiliations: [Event::Affiliation.new])

    end

    def verify_email
      return redirect_to welcome_first_index_path unless current_user(allow_unverified: true)&.unverified?

      @login = Login.create!(state: { purpose: "first", return_to: first_index_path }, user: current_user(allow_unverified: true))

      cookies.signed["browser_token_#{@login.hashid}"] = { value: @login.browser_token, expires: Login::EXPIRATION.from_now }

      redirect_to choose_login_preference_login_path(@login)
    end

    def create
      program = nil
      program = "first-worlds-2026-macbook" if ["student_leader", "student_member"].include?(user_params.dig(:affiliations_attributes, "0", "role"))

      unless User.where(email: user_params[:email]).exists?
        user_referral = nil
        if user_ref_params[:user_referral].present?
          user_referral = Raffle.find_by_hashid(user_ref_params[:user_referral])

          # the referral not being eligible should never happen because users should not be able to get a link if program or user is not eligible for referral link
          # however still adding here because it could eventually be possible that a user becomes ineligible or a program becomes ineligible
          if user_referral.nil? || !user_referral.program_allows_referrals? || !user_referral.user_allows_referrals?
            flash[:error] = "We couldn't find that referral link!"

            redirect_to welcome_first_index_path and return
          end
        end

        @user = User.new(user_params)
        @user.creation_method = :first_robotics_form
        @user.save!

        # An anonymous visitor only has a session if they arrived via a
        # referral link (see Referral::LinksController#show). No session means
        # no clicks to attribute, so there is nothing to transfer.
        current_session&.referral_attributions&.where(user_id: nil)&.find_each do |attribution|
          attribution.update!(user: @user)
        end

        if program.present?
          raf = Raffle.find_or_create_by!(user: @user, program:)
          raf.update!(referring_raffle: user_referral) if user_referral.present?
        end

        create_session(user: @user, verified: false)

        redirect_to first_index_path and return
      end

      @user = User.find_by!(email: user_params[:email])

      if Rails.cache.increment("login:#{@user.id}", 1, expires_in: 1.hour).to_i > 10
        flash.now[:error] = "You're creating too many logins. Please try again later."
        render :new, status: :unprocessable_content
        return
      end

      current_session&.referral_attributions&.where(user_id: nil)&.find_each do |attribution|
        attribution.update!(user: @user)
      end

      @login = Login.create!(state: { purpose: "first", return_to: first_index_path, user_params:, raffle: program }, user: @user)

      cookies.signed["browser_token_#{@login.hashid}"] = { value: @login.browser_token, expires: Login::EXPIRATION.from_now }

      redirect_to choose_login_preference_login_path(@login)
    rescue ActiveRecord::RecordInvalid => e
      flash.now[:error] = e.record.errors.full_messages.to_sentence

      render :new, status: :unprocessable_content
    end

    private

    def user_params
      params.require(:user).permit(:email, :full_name, affiliations_attributes: [:league, :team_number, :name, :team_name, :role])
    end

    def user_ref_params
      params.permit(:user_referral)
    end

    def load_team_community
      user = current_user(allow_unverified: true)
      affiliation = user&.affiliations&.find_by(name: "first")
      return unless affiliation && affiliation.league.present? && affiliation.team_number.present?

      @first_affiliation = affiliation
      @team_event = Event::Affiliation.matching_first_event_for(user)
      return if @team_event

      peer_user_ids = Event::Affiliation
                      .where(affiliable_type: "User", name: "first")
                      .where("metadata ->> 'league' = ?", affiliation.league)
                      .where("metadata ->> 'team_number' = ?", affiliation.team_number)
                      .where.not(affiliable_id: user.id)
                      .pluck(:affiliable_id)

      @teammates = User
                   .where(id: peer_user_ids)
                   .order(Arel.sql("verified DESC NULLS LAST, created_at DESC"))
                   .limit(5)
                   .to_a
      @teammates_total = peer_user_ids.size
    end

  end
end
