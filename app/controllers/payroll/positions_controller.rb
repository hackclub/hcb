# frozen_string_literal: true

module Payroll
  class PositionsController < ApplicationController
    include SetEvent

    CONTRACT_RELEVANT_ATTRIBUTES = %w[title rate_cents rate_unit start_date end_date description combine_contract_attachment].freeze

    skip_before_action :signed_in_user, only: :onboarding
    before_action :set_event, only: [:new, :create]
    before_action :set_position, only: [:show, :edit, :update, :contract, :terminate, :renew, :create_renewal]

    def show
      authorize! @position
      @frame = params[:frame].present?
      invoice = @position.invoices.build
      @can_review = allowed_to?(:approve?, invoice)
      @can_upload_invoice = allowed_to?(:on_behalf?, invoice)
      @renewal_chain = @position.renewal_chain
      @renewal = @position.renewal
      @invoices = @position.chain_invoices.includes(:reviewed_by, :payroll_position, payment: { current_attempt: { payout: :ledger_item } }).order(created_at: :desc)
      @payments = @position.payee.payments.order(created_at: :desc)

      @position.contract&.party(:organizer)&.sync_with_docuseal

      render :show, layout: !@frame
    end

    def onboarding
      @position = Payroll::Position.find_by_hashid!(params[:id])

      # The onboarding emails add the invited address as `email`, so pass it
      # on to fill in the sign-in form.
      unless signed_in?
        skip_verify_authorized!
        return redirect_to auth_users_path(return_to: request.original_url, require_reload: true, email: params[:email])
      end

      authorize! @position

      @contractor_party = @position.contract&.party(:contractor)
      @contractor_party.sync_with_docuseal
    rescue Authz::NotAuthorized
      @invited_email = User.new(email: @position.payee.email).redacted_email
      @return_to = root_path
      render "users/logout", layout: "login", status: :forbidden
    end

    def new
      authorize! @event, with: Payroll::PositionPolicy
      @payee = @event.payees.not_archived.find_by_hashid(params[:payee_id]) if params[:payee_id].present?
      render layout: "transfer"
    end

    def create
      authorize! @event, with: Payroll::PositionPolicy

      @payee = @event.payees.not_archived.find_by_hashid(position_params[:payee_id])
      @position = Payroll::Position.new(
        payee: @payee,
        title: position_params[:title],
        rate_cents: Monetize.parse(position_params[:rate]).cents,
        rate_unit: position_params[:rate_unit].presence || "hour",
        start_date: position_params[:starts_on],
        end_date: position_params[:ends_on],
        description: position_params[:purpose],
        combine_contract_attachment: position_params[:combine_contract_attachment].nil? || position_params[:combine_contract_attachment],
        manager_id: position_params[:manager_id]
      )

      if @payee.nil?
        flash.now[:error] = "Please choose a recipient for this contract."
        return render :new, layout: "transfer", status: :unprocessable_content
      end

      if (attachment = Array(position_params[:file]).compact_blank.first)
        @position.file.attach(attachment)
      end

      if @position.save
        if send_contract_for_position!
          redirect_to contract_payroll_position_path(@position)
        else
          redirect_to edit_payroll_position_path(@position)
        end
      else
        flash[:error] = @position.errors.full_messages.to_sentence
        render :new, layout: "transfer", status: :unprocessable_content
      end
    end

    # Display-only: never creates or sends a contract as a side effect of a
    # GET, so this action stays safe (idempotent, no external calls). Sending
    # happens from #create/#update instead.
    def contract
      authorize! @position
      @contract = @position.contracts.not_voided.order(created_at: :desc).first

      if @contract.nil?
        flash[:error] = "We couldn't send this contract for signing. Please review the details and save again to retry."
        redirect_to edit_payroll_position_path(@position) and return
      end

      @organizer_party = @contract.party(:organizer)
      @can_sign_as_organizer = @organizer_party.user_id == current_user.id
      render layout: "transfer"
    end

    def edit
      authorize! @position
      @payee = @position.payee
      render layout: "transfer"
    end

    def update
      authorize! @position

      @position.assign_attributes({
        title: position_params[:title],
        rate_cents: Monetize.parse(position_params[:rate]).cents,
        rate_unit: position_params[:rate_unit].presence,
        # A renewal always starts right after the contract it renews
        start_date: (position_params[:starts_on] unless @position.renewal_of),
        end_date: position_params[:ends_on],
        description: position_params[:purpose],
        combine_contract_attachment: position_params[:combine_contract_attachment],
        manager_id: position_params[:manager_id]
      }.compact)
      attachment = Array(position_params[:file]).compact_blank.first
      @position.file.attach(attachment) if attachment

      will_void_contract = contract_terms_changed?(attachment_changed: attachment.present?)
      authorize! @position, to: :void_pending_contract? if will_void_contract

      if @position.save
        void_pending_contract! if will_void_contract

        if send_contract_for_position!
          redirect_to contract_payroll_position_path(@position)
        else
          redirect_to edit_payroll_position_path(@position)
        end
      else
        @payee = @position.payee
        flash[:error] = @position.errors.full_messages.to_sentence
        render :edit, layout: "transfer", status: :unprocessable_content
      end
    end

    def renew
      authorize! @position
      @renewal = @position.build_renewal
      render layout: "transfer"
    end

    def create_renewal
      authorize! @position

      @renewal = @position.build_renewal
      @renewal.assign_attributes({
        title: position_params[:title],
        rate_cents: Monetize.parse(position_params[:rate]).cents,
        rate_unit: position_params[:rate_unit].presence,
        end_date: position_params[:ends_on],
        description: position_params[:purpose],
        combine_contract_attachment: position_params[:combine_contract_attachment],
        manager_id: position_params[:manager_id]
      }.compact)
      attachment = Array(position_params[:file]).compact_blank.first
      @renewal.file.attach(attachment) if attachment

      # Locking the renewed position keeps two concurrent submissions from
      # both passing the one-renewal-at-a-time check.
      saved = @position.with_lock { @renewal.save }

      if saved
        @position = @renewal
        if send_contract_for_position!
          redirect_to contract_payroll_position_path(@position)
        else
          redirect_to edit_payroll_position_path(@position)
        end
      else
        flash.now[:error] = @renewal.errors.full_messages.to_sentence
        render :renew, layout: "transfer", status: :unprocessable_content
      end
    end

    def terminate
      authorize! @position

      if @position.terminatable?
        canceling_renewal = @position.unsigned_renewal?
        @position.terminate!

        flash[:success] = canceling_renewal ? "Contract renewal canceled" : "Contractor position successfully terminated"
      else
        flash[:error] = "This contractor position can't be terminated"
      end

      redirect_to payroll_position_path(@position)
    end

    private

    def set_position
      @position = Payroll::Position.find_by_hashid!(params[:id])
      @event = @position.event
    end

    def contract_terms_changed?(attachment_changed:)
      attachment_changed || (@position.changes.keys & CONTRACT_RELEVANT_ATTRIBUTES).any?
    end

    # At most one non-voided contract exists per position (enforced by
    # Contract#one_non_void_contract), so there's only ever one to void here.
    def void_pending_contract!
      contract = @position.contracts.where(aasm_state: [:pending, :sent]).first
      contract&.tap { |c| c.mark_voided!(reissuing: true) }
    end

    # Ensures the position has an active (not-voided) contract, returning
    # whether one exists afterwards. No-ops (returns true) if one already
    # exists (e.g. an edit that didn't change contract-relevant fields), so
    # this is safe to call unconditionally after save — it also doubles as
    # the retry path if a previous send attempt failed. Looking up the
    # unlinked voided contract (rather than requiring the caller to pass one
    # in) means a retry after a failed send still reissues off the right
    # contract, even across separate requests.
    def send_contract_for_position!
      return true if @position.contracts.not_voided.exists?

      reissue_of = @position.contracts.where(aasm_state: :voided).where.missing(:reissued_contract).order(created_at: :desc).first
      @position.send_contract(organizer_user: current_user, reissue_of:)
      true
    rescue Faraday::Error => e
      Rails.error.report(e, context: { payroll_position_id: @position.id })
      flash[:error] = "We couldn't send this contract for signing right now. Please try again in a moment."
      false
    end

    def position_params
      params.require(:contractor).permit(:title, :rate, :rate_unit, :starts_on, :ends_on, :purpose, :payee_id, :combine_contract_attachment, :manager_id, file: [])
    end

  end
end
