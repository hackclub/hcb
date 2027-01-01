# frozen_string_literal: true

class Contract
  class PartiesController < ApplicationController
    before_action :set_party
    skip_before_action :signed_in_user, only: [:show, :completed]

    def show
      begin
        authorize! @party
      rescue Authz::NotAuthorized
        if signed_in?
          raise
        else
          skip_verify_authorized!
          return redirect_to auth_users_path(return_to: contract_party_path(@party)), flash: { info: "To continue, please sign in with the email that you received the invitation with." }
        end
      end

      if @party.signed? && !(@contract.contractable.is_a?(Event::Application) && @party.hcb?)
        redirect_to completed_contract_party_path(@party)
        return
      elsif @contract.voided?
        # An old link to a reissued contract leads to its replacement, but only for the same person (a cosigner can change on reissue)
        reissued = @contract.latest_reissued_contract
        replacement = reissued.party(@party.role) if reissued&.sent? || reissued&.signed?
        if replacement && (replacement.hcb? || replacement.email&.casecmp?(@party.email))
          return redirect_to contract_party_path(replacement)
        end

        @contracts = signed_in? ? current_user.contracts.sent.select { |contract| contract.party(:signee).present? } : []
        render "contract/parties/voided"
        return
      elsif @contract.pending?
        flash[:error] = "This contract has not been sent yet. Try again later."
        Rails.error.unexpected("Contract not sent, but user is trying to sign it. Party ID: #{@party.id}")
        redirect_to root_path
        return
      end
    end

    def resend
      authorize! @party
      @party.notify

      flash[:success] = "Contract resent to #{@party.email}."
      redirect_back(fallback_location: @contract.redirect_path)
    end

    def completed
      authorize! @party
      if (@party.signee? && @contract.signed?) || @party.contractor?
        case @contract.contractable
        when Event::Application
          # The applicant lands straight on their application's status page
          # rather than the "thanks for signing" page, so celebrate there.
          confetti!
          redirect_to application_path(@contract.contractable)
        when OrganizerPositionInvite
          redirect_to organizer_position_invite_path(@contract.contractable)
        when Payroll::Position
          redirect_to onboarding_payroll_position_path(@contract.contractable)
        end

        return
      end

      # A position's link goes to the org's page for it.
      page_rule = @contract.contractable.is_a?(Payroll::Position) ? :view_details? : :show?

      if signed_in? && allowed_to?(page_rule, @contract.contractable)
        @contractable_link_label = @contract.contractable.contractable_link_label
        @contractable_link_path = @contract.contractable.contractable_link_path
      end
      confetti!
    end

    private

    def set_party
      @party = Contract::Party.find_by_hashid!(params[:id])
      @contract = @party.contract
    end

  end

end
