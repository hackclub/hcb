# frozen_string_literal: true

module PaymentService
  # Checks and submits a payment an organizer has filled in. The web form and
  # the v4 API both go through here, so they follow the same rules. Callers
  # authorize first, and pick the payee from the org's own.
  class Create
    # What's wrong with the payment, worded for the organizer.
    class Error < ArgumentError; end

    # payout_method_type is a LegalEntity::PayoutMethod details class name. It
    # and payout_method_attrs only apply to managed payees: everyone else enters
    # their own payout details.
    def initialize(payment:, files:, upload_method:, payout_method_type: nil, payout_method_attrs: {})
      @payment = payment
      @files = files
      @upload_method = upload_method
      @payout_method_type = payout_method_type
      @payout_method_attrs = payout_method_attrs
    end

    def run!
      validate!

      ActiveRecord::Base.transaction do
        # On the manual path the payee has a managed legal entity (created on the
        # recipient step); the payout method the organizer entered is saved here.
        save_payout_method! if new_payout_method?

        @payment.save!

        ::ReceiptService::Create.new(
          uploader: @payment.creator,
          attachments: @files,
          upload_method: @upload_method,
          receiptable: @payment
        ).run!
      end

      @payment
    end

    private

    def validate!
      raise Error, "Please choose a recipient for this payment." if @payment.payee.nil?
      raise Error, "Please attach a receipt or invoice for this payment." if @files.blank?

      if legal_entity&.managed? && legal_entity.default_payout_method.nil? && !known_payout_method_type?
        raise Error, "Please choose a payout method for this payment."
      end

      balance_cents = @payment.payee.event.balance_available_v2_cents
      if @payment.amount_cents.to_i > balance_cents
        raise Error, "Your organization doesn't have enough money to send this payment! Your balance is #{ApplicationController.helpers.render_money(balance_cents)}."
      end
    end

    def legal_entity = @payment.payee.legal_entity

    def known_payout_method_type?
      LegalEntity::PayoutMethod.details_class_for(@payout_method_type).present?
    end

    def new_payout_method?
      return false unless legal_entity&.managed? && known_payout_method_type?

      # ACH methods pre-fills existing payout details with masked values (ex ••••1234)
      legal_entity.default_payout_method.nil? || @payout_method_attrs.values.none? { |value| value.to_s.include?("•") }
    end

    def save_payout_method!
      LegalEntity::PayoutMethodService::Update.new(
        legal_entity:,
        details_type: @payout_method_type,
        details_attrs: @payout_method_attrs,
        make_default: true
      ).run!
    end

  end
end
